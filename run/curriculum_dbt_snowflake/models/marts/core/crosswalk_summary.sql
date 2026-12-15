
  
    

create or replace transient table CURRICULUM_DB.core.crosswalk_summary
    
    
    
    as (-- Linkage rate by source system and rule. Feeds the "linkage rate" and
-- "match accuracy" measures: review a sample of exact_name_dob rows by hand.
select
    source_system,
    match_rule,
    count(*)                                   as records,
    count(distinct master_student_key)         as distinct_master_students,
    round(100.0 * count(*)
          / sum(count(*)) over (partition by source_system), 2) as pct_of_source
from CURRICULUM_DB.int.int_crosswalk
group by 1, 2
order by 1, 2
    )
;


  