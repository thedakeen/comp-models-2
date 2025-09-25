SET search_path TO lae, public;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- STUDENTS
WITH names AS (
    SELECT unnest(ARRAY[
                      'Aruzhan','Nursultan','Ayan','Alina','Daulet','Dana','Rustam','Miras',
                  'Aruzat','Madi','Kamila','Adil','Madina','Sanzhar','Kira','Roman',
                  'Sultan','Assem','Bakyt','Nikita','Arman','Aliya','Yerkebulan','Zhansaya',
                  'Yerassyl','Elena','Tima','Sofia','Diana','Azamat'
                      ]) AS fn
)
INSERT INTO students (full_name, birthdate, gender, group_code)
SELECT
    fn || ' ' || substr(md5(random()::text),1,7),
    date '2003-01-01' + (random()*800)::int,
    (ARRAY['M','F','X'])[1 + floor(random()*3)]::text,
    'G' || lpad(((row_number() over()) % 5 + 1)::text, 2, '0')
FROM names;

--  COURSES
INSERT INTO courses (title, instructor, ects) VALUES
                                                  ('Affective Computing', 'Dr. Petrov', 5),
                                                  ('Learning Analytics',  'Prof. Kim',   6),
                                                  ('Signal Processing',   'Dr. Zhang',   4),
                                                  ('Human-Computer Interaction','Dr. Lee',5),
                                                  ('Educational Data Mining','Prof. Ivanov', 6);

-- CLASSES
-- 4 занятия на каждый из 5 курсов в сентябре/октябре 2025
WITH course_list AS (
    SELECT course_id FROM courses ORDER BY title
),
     grid AS (
         SELECT c.course_id, gs AS n
         FROM course_list c
                  CROSS JOIN generate_series(0,3) gs
     )
INSERT INTO classes (course_id, class_date, topic, modality)
SELECT
    course_id,
    timestamp '2025-09-05 10:00' + (n * interval '7 days') + ((random()*3)::int * interval '2 hours'),
    'Topic #'|| (n+1),
    (CASE WHEN random() < 0.5 THEN 'online' ELSE 'offline' END)
FROM grid;

-- Каждый студент записывается случайно на 2–3 курса
WITH s AS (
    SELECT student_id FROM students
),
     c AS (
         SELECT course_id FROM courses
     ),
     picked AS (
         SELECT s.student_id,
                (ARRAY(SELECT course_id FROM courses ORDER BY random() LIMIT 2 + (random()<0.5)::int)) AS pick
         FROM s
     )
INSERT INTO enrollments(student_id, course_id, enroll_date, status)
SELECT
    student_id, unnest(pick),
    date '2025-09-01' - (random()*10)::int,
    (ARRAY['active','active','active','completed'])[1 + floor(random()*4)]::text
FROM picked;

SELECT count(*) FROM enrollments;

-- ---------- EMOTION EVENTS (>=300) ----------
-- Для каждого занятия и каждого зачисленного студента по курсу 3–10 событий
WITH cl AS (
    SELECT cl.class_id, cl.course_id, cl.class_date FROM classes cl
),
     es AS (
         SELECT e.student_id, e.course_id FROM enrollments e WHERE status IN ('active','completed')
     ),
     pairs AS (
         SELECT cl.class_id, cl.class_date, es.student_id
         FROM cl
                  JOIN es ON es.course_id = cl.course_id
     ),
     expanded AS (
         SELECT
             class_id, class_date, student_id,
             3 + (random()*7)::int AS k
         FROM pairs
     )
INSERT INTO emotion_events (class_id, student_id, ts, source, dominant_emotion, valence, arousal, confidence)
SELECT
    e.class_id,
    e.student_id,
    e.class_date + make_interval(mins => (random()*160)::int, secs => (random()*59)::int),
    (ARRAY['video','audio','text'])[1 + floor(random()*3)]::text,
    (ARRAY['neutral','happy','happy','sad','angry','surprise','fear'])[1 + floor(random()*7)]::text,
    round((random()*2 - 1)::numeric, 3),           -- [-1,1]
    round(random()::numeric, 3),                   -- [0,1]
    round((0.5 + random()/2)::numeric, 3)          -- [0.5..1.0]
FROM expanded e,
    LATERAL generate_series(1, e.k);
