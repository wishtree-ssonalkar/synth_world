SELECT * FROM gold_scn1.gold_driver_findings
WHERE LOWER(run_id) LIKE '%probe%'
ORDER BY run_id, created_at;
