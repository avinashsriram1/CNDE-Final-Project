-- OPTIONAL: Run after both Gold tables have the COM/RES schema from scripts 03 and 04.
-- Full-row EXCEPT ALL includes both scores, ranks, gates, and legacy COM aliases.
-- EXCEPT ALL aligns columns by position; the two Gold scripts emit the same order.
-- The December 6 mixed-version run returned zero differences in each direction.
-- Run 05_validation.sql separately to check coverage and Silver-to-CSV agreement.
WITH rebuilt_only AS (
    SELECT * FROM workspace.cnde_gold.state_gap_score_rebuilt
    EXCEPT ALL
    SELECT * FROM workspace.cnde_gold.state_gap_score
), original_only AS (
    SELECT * FROM workspace.cnde_gold.state_gap_score
    EXCEPT ALL
    SELECT * FROM workspace.cnde_gold.state_gap_score_rebuilt
)
SELECT 'Rebuilt only' AS difference_type, COUNT(*) AS differences
FROM rebuilt_only
UNION ALL
SELECT 'Original only' AS difference_type, COUNT(*) AS differences
FROM original_only;
