Даулет Кенес 7M06112-ТИИ

## 1) ER-диаграмма
Сущности:
- **students**(student_id, full_name, birthdate, gender, group_code)
- **courses**(course_id, title, instructor, ects)
- **classes**(class_id, course_id→courses, class_date, topic, modality)
- **enrollments**(student_id→students, course_id→courses, enroll_date, status) — PK (student_id, course_id)
- **emotion_events**(event_id, class_id→classes, student_id→students, ts, source, dominant_emotion→emotions_dict,
  valence[-1..1], arousal[0..1], confidence[0..1])
- **emotions_dict**(emotion_code PK)
- **class_emotion_rollup**(class_id PK, events_count, avg_valence, avg_arousal, updated_at)
- **audit_log**(audit_id, action, details, created_at)

![img.png](img.png)

Связи: students–enrollments (1:M), courses–enrollments (1:M), courses–classes (1:M), classes–emotion_events (1:M), students–emotion_events (1:M), emotions_dict–emotion_events (1:M)

## 2) Нормализация до 3НФ
- **1НФ**: атомарные типы, явные ключи.
- **2НФ**: в **enrollments** нет частичных зависимостей от составного PK; неключевые атрибуты зависят от (student_id, course_id).
- **3НФ**: нет транзитивных зависимостей (emotion name вынесен в **emotions_dict**; агрегаты вынесены в отдельную таблицу **class_emotion_rollup**, чтобы не нарушать нормальные формы в операционном слое).

## 3) Ограничения целостности
- PK/FK на всех связях; CHECK по диапазонам (valence, arousal, confidence)
- Триггер **check_event_enrollment** гарантируетчто событие возможно только для зачисленного студента по курсу занятия

## 4) Индексы
- `idx_classes_course(course_id)` — ускоряет JOIN/фильтры классов по курсам
- `idx_events_class_ts(class_id, ts)` — критично для временных фильтров и отчётов «по занятию во временных окнах»
- `idx_events_dominant(dominant_emotion)` — ускоряет группировки/фильтры по эмоции и TOP-N отчёты
-  `idx_events_student(student_id, class_id)` полезен для персональных временных рядов и ранжирования по студенту

EXPLAIN ANALYZE

WITH INDEX

![img_1.png](img_1.png)

WITHOUT INDEX

![img_2.png](img_2.png)

С индексом: cost=5.08..41.65

Без: cost=27.53..64.10

Планировщик оценивает работу дороже без составного индекса, потому что селективность хуже на уровне индекса


## 5) VIEW
- **VIEW student_session_emotions** — частый отчёт по занятию и студенту: count, avg(valence/arousal), top emotion
- **MATERIALIZED VIEW course_weekly_emotion_stats** — недельные сводки по курсам, for caching

## 6) Окна
- Скользящее среднее **valence** (окно 5 событий) персональная динамика.
- Ранжирование занятий по среднему **confidence** выявление лучших сессий.
- доля negative-valence на студента vs средняя по его группе и курсу

## 7) Транзакция и аудит
- Функция **recalc_class_rollup** пересчитывает агрегаты класса и пишет запись в **audit_log**
- Пример явно запускается в `BEGIN…COMMIT`. Нарушение бизнес-правила (вставка события незачисленного студента вызывает ошибку -> ROLLBACK)

## 8) Индексы и планы
- Фильтр по `(class_id, ts BETWEEN …)` должен использовать `idx_events_class_ts`
- Группировка по `dominant_emotion` выигрывает за счёт индекса при больших объёмах (быстрее сорт/агрегация)
  Сделайте **EXPLAIN (ANALYZE, BUFFERS)** до/после (для «до» временно удалите соответствующий индекс) и приложите скриншоты.

## 9) SQL / NoSQL
- **Проще в Postgres**: строгая ссылочная целостность, богатый SQL (окна/CTE/HAVING), транзакции, нормализация, триггеры
- **Сложнее**: избыточные JOIN при сложных отчётах, необходимость проектировать индексы под запросы, миграции схемы
- **Mongo** упростил бы локальные агрегаты по документу занятия, но усложнил бы кросс-документные корреляции и зачисление