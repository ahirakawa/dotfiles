-- DuckDB で実行する。パスは自分の環境に合わせて書き換える。
--   duckdb < docs/queries.sql

-- 点検の合否ごとの件数（日別）
SELECT CAST(ts AS DATE) AS day, verdict, count(*) AS n
FROM read_json_auto('~/.local/share/agent-report-gate/gate.jsonl')
GROUP BY ALL
ORDER BY day, verdict;

-- 落ちた決まりの多い順
SELECT issue, count(*) AS n
FROM (
  SELECT unnest(issues) AS issue
  FROM read_json_auto('~/.local/share/agent-report-gate/gate.jsonl')
  WHERE verdict IN ('block', 'exhausted')
)
GROUP BY issue
ORDER BY n DESC
LIMIT 20;

-- 2 回差し戻しても直らなかったセッション
SELECT ts, session_id, issues
FROM read_json_auto('~/.local/share/agent-report-gate/gate.jsonl')
WHERE verdict = 'exhausted'
ORDER BY ts DESC;

-- ゲート自身のエラー
SELECT ts, session_id, error
FROM read_json_auto('~/.local/share/agent-report-gate/gate.jsonl')
WHERE verdict = 'error'
ORDER BY ts DESC;

-- 修正依頼の割合（週別）。extract.jsonl は report-gate extract の出力、
-- labels.jsonl は docs/classify-prompt.md で分類した結果（id は extract.jsonl の行番号、1 始まり）。
WITH prompts AS (
  SELECT row_number() OVER () AS id, *
  FROM read_json_auto('extract.jsonl')
)
SELECT date_trunc('week', p.ts) AS week,
       count(*) FILTER (WHERE l.label <> 'agent') AS human_prompts,
       count(*) FILTER (WHERE l.label = 'correction') AS corrections,
       round(100.0 * count(*) FILTER (WHERE l.label = 'correction')
             / nullif(count(*) FILTER (WHERE l.label <> 'agent'), 0), 1) AS correction_pct
FROM prompts p
JOIN read_json_auto('labels.jsonl') l USING (id)
GROUP BY week
ORDER BY week;
