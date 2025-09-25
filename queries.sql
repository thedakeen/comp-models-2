SET search_path TO lae, public;

-- (1) БАЗОВЫЕ ВЫБОРКИ + ФИЛЬТРЫ
-- Все события 'happy' c confidence >= 0.8 за последние 7 дней от now()
SELECT *
FROM emotion_events
WHERE dominant_emotion = 'happy'
  AND confidence >= 0.8
  AND ts >= now() - interval '7 days'
ORDER BY ts DESC;

-- (2) JOIN-аналитика: для каждого курса средние valence и arousal по всем классам
SELECT
    c.course_id, c.title,
    AVG(ee.valence)::numeric(6,4) AS avg_valence,
    AVG(ee.arousal)::numeric(6,4) AS avg_arousal
FROM courses c
         JOIN classes cl ON cl.course_id = c.course_id
         JOIN emotion_events ee ON ee.class_id = cl.class_id
GROUP BY c.course_id, c.title
ORDER BY c.title;

-- (3) ГРУППИРОВКИ + HAVING
-- ТОП-3 эмоции по частоте в конкретном курсе/неделе, если их доля > 20%
-- Параметры: :p_course_id, :p_week_start (date)
WITH week_events AS (
    SELECT ee.*
    FROM emotion_events ee
             JOIN classes cl ON cl.class_id = ee.class_id
    WHERE cl.course_id = :p_course_id
      AND date_trunc('week', cl.class_date)::date = :p_week_start
    ),
    tot AS (SELECT COUNT(*) AS total FROM week_events),
    ranked AS (
SELECT dominant_emotion, COUNT(*) AS cnt,
    (COUNT(*)::numeric / (SELECT total FROM tot)) AS share,
    RANK() OVER (ORDER BY COUNT(*) DESC) AS rnk
FROM week_events
GROUP BY dominant_emotion
    )
SELECT dominant_emotion, cnt, share
FROM ranked
WHERE rnk <= 3 AND share > 0.20
ORDER BY cnt DESC;

-- (4) ОКНА: скользящее среднее valence по времени на студента
-- окно 5 событий (4 предыдущих + текущее)
SELECT
    student_id, ts, valence,
    AVG(valence) OVER (
        PARTITION BY student_id
        ORDER BY ts
        ROWS BETWEEN 4 PRECEDING AND CURRENT ROW
        ) AS valence_ma5
FROM emotion_events
ORDER BY student_id, ts;

-- (5) ОКНА: ранжирование занятий по среднему confidence у каждого студента
WITH per_class AS (
    SELECT
        ee.student_id, ee.class_id,
        AVG(ee.confidence) AS avg_confidence
    FROM emotion_events ee
    GROUP BY ee.student_id, ee.class_id
)
SELECT
    student_id, class_id, avg_confidence,
    DENSE_RANK() OVER (PARTITION BY student_id ORDER BY avg_confidence DESC) AS rank_by_conf
FROM per_class
ORDER BY student_id, rank_by_conf;

-- (6) CTE / Подзапросы:
-- Студенты, у кого доля negative-valence (<0) событий выше среднего по их группе и курсу
-- Параметр: :p_course_id
WITH ev AS (
    SELECT ee.student_id, s.group_code, cl.course_id,
           COUNT(*) FILTER (WHERE ee.valence < 0) AS neg_cnt,
        COUNT(*) AS total_cnt
    FROM emotion_events ee
             JOIN students s ON s.student_id = ee.student_id
             JOIN classes cl ON cl.class_id = ee.class_id
    WHERE cl.course_id = :p_course_id
    GROUP BY ee.student_id, s.group_code, cl.course_id
),
     group_avg AS (
         SELECT group_code, course_id,
                AVG( (neg_cnt::numeric) / NULLIF(total_cnt,0) ) AS avg_neg_share
         FROM ev
         GROUP BY group_code, course_id
     )
SELECT e.student_id, e.group_code, (e.neg_cnt::numeric / e.total_cnt) AS neg_share,
       ga.avg_neg_share
FROM ev e
         JOIN group_avg ga
              ON ga.group_code = e.group_code AND ga.course_id = e.course_id
WHERE (e.neg_cnt::numeric / e.total_cnt) > ga.avg_neg_share
ORDER BY e.group_code, neg_share DESC;

-- (7) VIEW: уже создан student_session_emotions
SELECT * FROM student_session_emotions ORDER BY class_id, student_id LIMIT 20;

-- (8) ТРАНЗАКЦИЯ: пересчёт rollup + запись в audit (пример)
-- Параметр: :p_class_id
BEGIN;
SELECT recalc_class_rollup(:p_class_id);
COMMIT;

-- Пример ROLLBACK при ошибке (вставим событие с незачисленным студентом)
-- Ожидаем срабатывание триггера и ROLLBACK
DO $$
    DECLARE
v_class uuid;
        v_student uuid;
BEGIN
SELECT class_id INTO v_class FROM classes LIMIT 1;
-- возьмём студента, который гарантированно НЕ зачислен на курс занятия
SELECT s.student_id INTO v_student
FROM students s
WHERE NOT EXISTS (
    SELECT 1 FROM enrollments e
                      JOIN classes c ON c.course_id = e.course_id
    WHERE e.student_id = s.student_id AND c.class_id = v_class
)
    LIMIT 1;

BEGIN
INSERT INTO emotion_events(class_id, student_id, ts, source, dominant_emotion, valence, arousal, confidence)
VALUES (v_class, v_student, now(), 'video', 'happy', 0.5, 0.5, 0.9);
EXCEPTION WHEN check_violation THEN
            RAISE NOTICE 'Integrity check worked: %', SQLERRM;
END;
    END$$;

-- (9) ИНДЕКСЫ И ПЛАНЫ
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM lae.emotion_events
WHERE class_id = '4deee592-dd8f-4c4e-8efc-50b3cb060ca7'
  AND ts BETWEEN '2025-09-05' AND '2025-10-31';

CREATE INDEX idx_events_class_ts ON emotion_events(class_id, ts);
DROP INDEX lae.idx_events_class_ts;

REFRESH MATERIALIZED VIEW course_weekly_emotion_stats;
