-- OPTIONAL: Requires the independently established original Gold table.
-- Full, bidirectional row-level reconciliation with original Gold.
-- Expected: two rows, each reporting differences = 0.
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
