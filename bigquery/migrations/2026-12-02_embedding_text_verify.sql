SELECT
  COUNT(*)                                                         AS n_rows,
  COUNTIF(embedding_text IS NOT NULL AND TRIM(embedding_text) != '') AS et_populated,
  -- every row must open with its own question_text, so the matcher's primary
  -- signal is never buried behind a phrasing
  COUNTIF(STARTS_WITH(embedding_text, question_text))              AS starts_with_qt,
  -- every phrasing must be present in the text it will be embedded from
  COUNTIF((SELECT COUNTIF(STRPOS(embedding_text, TRIM(p)) = 0)
           FROM UNNEST(example_phrasings) p) = 0)                  AS all_phrasings_in,
  -- the pipeline's three columns must still be untouched
  COUNTIF(ARRAY_LENGTH(IFNULL(embedding, [])) > 0)                 AS have_vec,
  COUNTIF(embedding_model IS NOT NULL)                             AS have_model,
  COUNTIF(embedded_at IS NOT NULL)                                 AS have_ts,
  MIN(LENGTH(embedding_text))                                      AS min_len,
  MAX(LENGTH(embedding_text))                                      AS max_len
FROM meta_scn1.meta_question
