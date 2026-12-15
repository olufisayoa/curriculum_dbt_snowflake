{{ config(materialized='table') }}

/*
  Student crosswalk: one row per source record per academic year, mapped to a
  persistent master student key.

  Tier 1  exact match on the shared student reference
          (ProSolution REFNO = OneGrade STUDENTREF = ProMonitor STUDENTID)
  Tier 2  exact match on normalised surname + forename + date of birth,
          accepted only when it points to exactly one anchor student
  Else    the record keeps its own key and is flagged 'unmatched',
          so nothing is dropped.

  ProSolution is the anchor (system of record for students).
  Place in: models/marts/core/intermediate/
*/

with source_records as (

    select
        'ProSolution'                                       as source_system,
        cast(studentdetailid as varchar)                    as source_record_id,
        trim(academicyearid)                                as academicyearid,
        upper(trim(refno))                                  as student_ref,
        regexp_replace(upper(surname), '[^A-Z]', '')        as surname_norm,
        regexp_replace(upper(firstforename), '[^A-Z]', '')  as forename_norm,
        cast(dateofbirth as date)                           as dob
    from {{ ref('stg_prosolution__student') }}

    union all

    select
        'OneGrade',
        cast(id as varchar),
        TRIM(academicyearid),
        upper(trim(studentref)),
        regexp_replace(upper(surname), '[^A-Z]', ''),
        regexp_replace(upper(split_part(forenames, ' ', 1)), '[^A-Z]', ''),
        cast(dob as date)
    from {{ ref('stg_onegrade__student') }}

    union all

    -- ProMonitor staging has no name or date of birth, so it can only use tier 1
    select
        'ProMonitor',
        cast(pmstudentid as varchar),
        TRIM(academicyearid),
        upper(trim(studentid)),
        null, 
        null, 
        null
    from {{ ref('stg_promonitor__student') }}

),

anchor as (
    select distinct academicyearid, student_ref, surname_norm, forename_norm, dob
    from source_records
    where source_system = 'ProSolution'
),

tier1 as (
    select
        s.source_system, s.source_record_id, s.academicyearid,
        a.student_ref        as master_ref,
        'exact_student_ref'  as match_rule
    from source_records s
    join (select distinct academicyearid, student_ref from anchor) a
      on TRIM(s.academicyearid) = TRIM(a.academicyearid) 
      and TRIM(s.student_ref) = TRIM(a.student_ref)
),

tier2 as (
    select
        s.source_system, s.source_record_id, s.academicyearid,
        min(a.student_ref)   as master_ref,
        'exact_name_dob'     as match_rule
    from source_records s
    join anchor a
      on  s.surname_norm  = a.surname_norm
      and s.forename_norm = a.forename_norm
      and s.dob           = a.dob
    where s.dob is not null
      and not exists (
          select 1 from tier1 t
          where t.source_system    = s.source_system
            and t.source_record_id = s.source_record_id
            and t.academicyearid   = s.academicyearid
      )
    group by 1, 2, 3
    having count(distinct a.student_ref) = 1      -- ambiguous matches are not accepted
),

matched as (
    select * from tier1
    union all
    select * from tier2
),

resolved as (
    select
        s.source_system,
        s.source_record_id,
        s.academicyearid,
        coalesce(m.master_ref, s.student_ref,
                 s.source_system || ':' || s.source_record_id)  as master_ref,
        coalesce(m.match_rule, 'unmatched')                     as match_rule
    from source_records s
    left join matched m
      on  s.source_system    = m.source_system
      and s.source_record_id = m.source_record_id
      and s.academicyearid   = m.academicyearid
)

select
    {{ dbt_utils.generate_surrogate_key(['source_system', 'source_record_id', 'academicyearid']) }} as crosswalk_key,
    -- persistent person across academic years
    {{ dbt_utils.generate_surrogate_key(['master_ref']) }}                                         as master_student_key,
    -- student per academic year: make the inputs match how StudentKey is built today
    {{ dbt_utils.generate_surrogate_key(['academicyearid', 'master_ref']) }}                       as student_key,
    source_system,
    source_record_id,
    academicyearid,
    master_ref                                                                                     as master_student_ref,
    match_rule
from resolved