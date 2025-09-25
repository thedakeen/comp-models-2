-- ---------- SCHEMA ----------
CREATE SCHEMA IF NOT EXISTS lae;
SET search_path TO lae, public;

-- ---------- DICTS ----------
CREATE TABLE emotions_dict (
                               emotion_code text PRIMARY KEY,
                               display_name text NOT NULL UNIQUE
);

INSERT INTO emotions_dict (emotion_code, display_name) VALUES
                                                           ('happy','Happy'),('sad','Sad'),('angry','Angry'),
                                                           ('surprise','Surprise'),('fear','Fear'),('neutral','Neutral')
    ON CONFLICT DO NOTHING;

-- ---------- CORE TABLES ----------
CREATE TABLE students (
                          student_id    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                          full_name     text NOT NULL,
                          birthdate     date NOT NULL,
                          gender        text NOT NULL CHECK (gender IN ('M','F','X')),
                          group_code    text NOT NULL
);

CREATE TABLE courses (
                         course_id     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                         title         text NOT NULL,
                         instructor    text NOT NULL,
                         ects          smallint NOT NULL CHECK (ects BETWEEN 1 AND 30)
);

CREATE TABLE classes (
                         class_id      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                         course_id     uuid NOT NULL REFERENCES courses(course_id) ON DELETE CASCADE,
                         class_date    timestamp NOT NULL,
                         topic         text NOT NULL,
                         modality      text NOT NULL CHECK (modality IN ('online','offline')),
                         UNIQUE (course_id, class_date)
);

CREATE TABLE enrollments (
                             student_id    uuid NOT NULL REFERENCES students(student_id) ON DELETE CASCADE,
                             course_id     uuid NOT NULL REFERENCES courses(course_id)  ON DELETE CASCADE,
                             enroll_date   date NOT NULL,
                             status        text NOT NULL CHECK (status IN ('active','dropped','completed')),
                             PRIMARY KEY (student_id, course_id)
);

CREATE TABLE emotion_events (
                                event_id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                                class_id          uuid NOT NULL REFERENCES classes(class_id) ON DELETE CASCADE,
                                student_id        uuid NOT NULL REFERENCES students(student_id) ON DELETE CASCADE,
                                ts                timestamp NOT NULL,
                                source            text NOT NULL CHECK (source IN ('video','audio','text')),
                                dominant_emotion  text NOT NULL REFERENCES emotions_dict(emotion_code),
                                valence           numeric(5,3) NOT NULL CHECK (valence BETWEEN -1.000 AND 1.000),
                                arousal           numeric(5,3) NOT NULL CHECK (arousal BETWEEN 0.000 AND 1.000),
                                confidence        numeric(5,3) NOT NULL CHECK (confidence BETWEEN 0.000 AND 1.000)
);

-- ---------- ROLLUP & AUDIT ----------
CREATE TABLE class_emotion_rollup (
                                      class_id      uuid PRIMARY KEY REFERENCES classes(class_id) ON DELETE CASCADE,
                                      events_count  integer NOT NULL DEFAULT 0 CHECK (events_count >= 0),
                                      avg_valence   numeric(6,4),
                                      avg_arousal   numeric(6,4),
                                      updated_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE audit_log (
                           audit_id      bigserial PRIMARY KEY,
                           action        text NOT NULL,
                           details       jsonb NOT NULL,
                           created_at    timestamptz NOT NULL DEFAULT now()
);

-- ---------- INDEXES (мин. 3 осмысленных) ----------
CREATE INDEX idx_classes_course ON classes(course_id);
CREATE INDEX idx_events_class_ts ON emotion_events(class_id, ts);
CREATE INDEX idx_events_dominant ON emotion_events(dominant_emotion);
-- Доп.: полезно для фильтров по уверенности/источнику
CREATE INDEX idx_events_student ON emotion_events(student_id, class_id);

-- top emotion (most frequent) через DISTINCT ON
CREATE OR REPLACE VIEW student_session_emotions AS
WITH base AS (
    SELECT
        ee.class_id,
        ee.student_id,
        COUNT(*)                         AS events_cnt,
        AVG(ee.valence)::numeric(6,4)    AS avg_valence,
        AVG(ee.arousal)::numeric(6,4)    AS avg_arousal
    FROM emotion_events ee
    GROUP BY ee.class_id, ee.student_id
),
     top_emotion AS (
         SELECT DISTINCT ON (class_id, student_id)
             class_id, student_id, dominant_emotion, cnt
         FROM (
                  SELECT
                      ee.class_id, ee.student_id, ee.dominant_emotion,
                      COUNT(*) AS cnt
                  FROM emotion_events ee
                  GROUP BY ee.class_id, ee.student_id, ee.dominant_emotion
              ) t
         ORDER BY class_id, student_id, cnt DESC, dominant_emotion
     )
SELECT
    b.class_id, b.student_id,
    b.events_cnt, b.avg_valence, b.avg_arousal,
    te.dominant_emotion AS top_emotion
FROM base b
         JOIN top_emotion te
              ON te.class_id = b.class_id AND te.student_id = b.student_id;

-- MATERIALIZED VIEW недельная статистика курса
CREATE MATERIALIZED VIEW IF NOT EXISTS course_weekly_emotion_stats AS
SELECT
    c.course_id,
    date_trunc('week', cl.class_date)::date AS week_start,
    COUNT(*) AS events_cnt,
    AVG(ee.valence)::numeric(6,4) AS avg_valence,
    AVG(ee.arousal)::numeric(6,4) AS avg_arousal
FROM emotion_events ee
         JOIN classes cl ON cl.class_id = ee.class_id
         JOIN courses c  ON c.course_id = cl.course_id
GROUP BY c.course_id, date_trunc('week', cl.class_date);

-- пересчёт rollup + запись в audit
CREATE OR REPLACE FUNCTION recalc_class_rollup(p_class_id uuid)
    RETURNS void
    LANGUAGE plpgsql AS $$
DECLARE
v_count int;
    v_avgv  numeric(6,4);
    v_avga  numeric(6,4);
BEGIN
SELECT COUNT(*), AVG(valence)::numeric(6,4), AVG(arousal)::numeric(6,4)
INTO v_count, v_avgv, v_avga
FROM emotion_events
WHERE class_id = p_class_id;

INSERT INTO class_emotion_rollup AS r (class_id, events_count, avg_valence, avg_arousal, updated_at)
VALUES (p_class_id, COALESCE(v_count,0), v_avgv, v_avga, now())
ON CONFLICT (class_id) DO UPDATE
                              SET events_count = EXCLUDED.events_count,
                              avg_valence  = EXCLUDED.avg_valence,
                              avg_arousal  = EXCLUDED.avg_arousal,
                              updated_at   = now();

INSERT INTO audit_log(action, details) VALUES
    ('recalc_class_rollup', jsonb_build_object('class_id', p_class_id, 'events_count', v_count, 'avg_valence', v_avgv, 'avg_arousal', v_avga));
END$$;

-- TRIGGER запрет событий для не зачисленного студента
-- Событие валидно только если студент записан на курс занятия status != dropped.
CREATE OR REPLACE FUNCTION trg_check_enrollment()
    RETURNS trigger
    LANGUAGE plpgsql AS $$
DECLARE
v_course uuid;
    v_ok     boolean;
BEGIN
SELECT course_id INTO v_course FROM classes WHERE class_id = NEW.class_id;
SELECT EXISTS (
    SELECT 1 FROM enrollments
    WHERE student_id = NEW.student_id
      AND course_id  = v_course
      AND status IN ('active','completed')
) INTO v_ok;

IF NOT v_ok THEN
        RAISE EXCEPTION 'Student % is not enrolled in course of class %', NEW.student_id, NEW.class_id
            USING ERRCODE = '23514';
END IF;

RETURN NEW;
END$$;

DROP TRIGGER IF EXISTS check_event_enrollment ON emotion_events;
CREATE TRIGGER check_event_enrollment
    BEFORE INSERT OR UPDATE ON emotion_events
                         FOR EACH ROW EXECUTE FUNCTION trg_check_enrollment();
