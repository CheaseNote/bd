-- Запрос 1. Активность пользователей по прослушиваниям.
-- Общий источник: user_song_listening_totals (агрегаты + подробная история).
-- Среднее взвешено по числу запусков, включая запуски с длительностью 0.
-- У многожанровой песни запуск учитывается в каждом ее жанре.
-- При равенстве частот топ-жанр выбирается по genre_id.
-- Накопительный итог показывает суммарное число запусков от наиболее активного
-- пользователя до текущей строки. Рамка ROWS задана явно; ID разрешает равенство.
WITH listening_stats AS (
    SELECT l.user_id, SUM(l.play_count) AS total_listenings,
           COUNT(*) AS unique_songs,
           COUNT(DISTINCT s.artist_id) AS unique_artists,
           MAX(l.last_listened_at) AS last_listened_at,
           ROUND(SUM(l.total_duration_seconds) / SUM(l.play_count), 2) AS avg_duration_seconds
    FROM public.user_song_listening_totals l
    JOIN public.songs s ON s.song_id = l.song_id
    GROUP BY l.user_id
), genre_positions AS (
    SELECT l.user_id, sg.genre_id,
           ROW_NUMBER() OVER (
               PARTITION BY l.user_id ORDER BY SUM(l.play_count) DESC, sg.genre_id
           ) AS position
    FROM public.user_song_listening_totals l
    JOIN public.song_genres sg ON sg.song_id = l.song_id
    GROUP BY l.user_id, sg.genre_id
)
SELECT u.user_id AS "Код пользователя", u.full_name AS "Имя пользователя",
       COALESCE(ls.total_listenings, 0) AS "Всего прослушиваний",
       COALESCE(ls.unique_songs, 0) AS "Уникальных треков",
       COALESCE(ls.unique_artists, 0) AS "Прослушано исполнителей",
       g.name AS "Топ-жанр", ls.last_listened_at AS "Последнее прослушивание", ls.avg_duration_seconds AS "Среднее время (сек.)",
       u.is_premium AS "Премиум-статус",
       SUM(COALESCE(ls.total_listenings, 0)) OVER (
           ORDER BY COALESCE(ls.total_listenings, 0) DESC, u.user_id
           ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
       ) AS "Накопительно прослушиваний"
FROM public.users u
LEFT JOIN listening_stats ls ON ls.user_id = u.user_id
LEFT JOIN genre_positions gp ON gp.user_id = u.user_id AND gp.position = 1
LEFT JOIN public.genres g ON g.genre_id = gp.genre_id
ORDER BY "Всего прослушиваний" DESC, u.user_id;

-- Запрос 2. Самые популярные треки сервиса.
-- Одна строка на трек: все его жанры перечислены через запятую.
-- Рейтинг популярности: число запусков, затем число уникальных слушателей.
-- DENSE_RANK дает одинаковое место при равенстве обоих показателей.
-- Средняя оценка берется из ratings, лайки/дизлайки — из song_reactions.
-- unplayed_songs ищет треки без связанных прослушиваний через LEFT JOIN ... IS NULL.
-- Они остаются в общем отчете с отдельным признаком «Нет прослушиваний».
WITH listening_stats AS (
    SELECT song_id, SUM(play_count) AS total_listenings,
           COUNT(DISTINCT user_id) AS unique_listeners
    FROM public.user_song_listening_totals GROUP BY song_id
), reaction_stats AS (
    SELECT song_id, COUNT(*) FILTER (WHERE reaction = 1) AS likes,
           COUNT(*) FILTER (WHERE reaction = -1) AS dislikes
    FROM public.ratings GROUP BY song_id
), rating_stats AS (
    SELECT song_id, ROUND(AVG(score), 2) AS avg_rating
    FROM public.ratings GROUP BY song_id
), genre_names AS (
    SELECT sg.song_id, STRING_AGG(g.name, ', ' ORDER BY g.name) AS genres
    FROM public.song_genres sg
    JOIN public.genres g ON g.genre_id = sg.genre_id
    GROUP BY sg.song_id
), unplayed_songs AS (
    SELECT s.song_id
    FROM public.songs s
    LEFT JOIN public.user_song_listening_totals l ON l.song_id = s.song_id
    WHERE l.song_id IS NULL
)
SELECT s.song_id AS "Код трека", s.title AS "Название трека", a.nickname AS "Исполнитель", gn.genres AS "Жанры",
       COALESCE(ls.total_listenings, 0) AS "Всего прослушиваний",
       COALESCE(ls.unique_listeners, 0) AS "Уникальных слушателей",
       COALESCE(rs.likes, 0) AS "Лайки", COALESCE(rs.dislikes, 0) AS "Дизлайки",
       rt.avg_rating AS "Средняя оценка",
       DENSE_RANK() OVER (
           ORDER BY COALESCE(ls.total_listenings, 0) DESC,
                    COALESCE(ls.unique_listeners, 0) DESC
       ) AS "Место в рейтинге",
       (up.song_id IS NOT NULL) AS "Нет прослушиваний"
FROM public.songs s
JOIN public.artists a ON a.artist_id = s.artist_id
LEFT JOIN listening_stats ls ON ls.song_id = s.song_id
LEFT JOIN reaction_stats rs ON rs.song_id = s.song_id
LEFT JOIN rating_stats rt ON rt.song_id = s.song_id
LEFT JOIN genre_names gn ON gn.song_id = s.song_id
LEFT JOIN unplayed_songs up ON up.song_id = s.song_id
ORDER BY "Место в рейтинге", s.song_id;

-- Запрос 3. Музыкальные предпочтения пользователей.
-- Используется последний снимок карты; топ — минимальная заданная top_position.
-- Положительная числовая оценка: 6–10, негативная: 1–5 (шкала не имеет середины).
-- Это оценки ratings, не лайки. Оценки и комментарии считаются за всю историю.
-- Уровень активности — исходное числовое app_activity последней карты;
-- В тестовом наборе активность = запуски + оценки + реакции + комментарии до снимка.
-- Частота в карте = число запусков за последние 30 дней / 30.
-- Топы карты определяются по числу запусков; равенство разрешается по ID.
-- Последняя карта создается после всех событий; оценки 6–10 считаются положительными.
-- Произвольные пороги «низкая/средняя/высокая» не вводятся.
-- LAG вычисляется по всей истории ДО выбора последней карты.
-- При отсутствии предыдущей карты сравнение остается NULL, а не нулем.
WITH map_history AS (
    SELECT map_id, user_id, formed_at, app_activity,
           LAG(app_activity) OVER (
               PARTITION BY user_id ORDER BY formed_at, map_id
           ) AS previous_activity
    FROM public.musical_maps
), latest_maps AS (
    SELECT DISTINCT ON (user_id) map_id, user_id, formed_at, app_activity, previous_activity
    FROM map_history
    ORDER BY user_id, formed_at DESC, map_id DESC
), rating_stats AS (
    SELECT user_id, COUNT(*) FILTER (WHERE score >= 6) AS positively_rated_songs,
           COUNT(*) FILTER (WHERE score <= 5) AS negative_ratings
    FROM public.ratings GROUP BY user_id
), comment_stats AS (
    SELECT user_id, COUNT(*) AS total_comments
    FROM public.comments GROUP BY user_id
)
SELECT u.user_id AS "Код пользователя", u.full_name AS "Имя пользователя", tg.name AS "Топ-жанр", ta.nickname AS "Топ-исполнитель",
       COALESCE(rs.positively_rated_songs, 0) AS "Положительных оценок",
       COALESCE(rs.negative_ratings, 0) AS "Негативных оценок",
       COALESCE(cs.total_comments, 0) AS "Всего комментариев",
       lm.app_activity AS "Уровень активности", lm.formed_at AS "Дата обновления карты",
       lm.previous_activity AS "Предыдущая активность",
       lm.app_activity - lm.previous_activity AS "Изменение активности"
FROM public.users u
LEFT JOIN latest_maps lm ON lm.user_id = u.user_id
LEFT JOIN LATERAL (
    SELECT g.name FROM public.map_genres mg
    JOIN public.genres g ON g.genre_id = mg.genre_id
    WHERE mg.map_id = lm.map_id AND mg.top_position IS NOT NULL
    ORDER BY mg.top_position LIMIT 1
) tg ON TRUE
LEFT JOIN LATERAL (
    SELECT a.nickname FROM public.map_artists ma
    JOIN public.artists a ON a.artist_id = ma.artist_id
    WHERE ma.map_id = lm.map_id AND ma.top_position IS NOT NULL
    ORDER BY ma.top_position LIMIT 1
) ta ON TRUE
LEFT JOIN rating_stats rs ON rs.user_id = u.user_id
LEFT JOIN comment_stats cs ON cs.user_id = u.user_id
ORDER BY u.user_id;


-- Запрос 4. Эффективность рекомендаций.
-- Показы рекомендаций: recommend в user_actions + song_actions для обоих типов аккаунтов.
-- Для обычных аккаунтов источники хранятся только как общие итоги в regular_source_stats.
-- Фактическое прослушивание имеет длительность > 0; дослушивание — строго >70%.
-- Доля и среднее рассчитаны среди фактических прослушиваний из рекомендаций.
-- Показы без запуска тоже учитываются. Это не конверсия уникальных показов в запуски.
-- Топ-3 жанра рекомендаций ранжированы по фактическим прослушиваниям, затем genre_id.
-- Одна итоговая строка по источнику recommendation; остальные источники исключены.
-- Среднее и процент без фактических прослушиваний остаются NULL (нет наблюдений).
WITH recommendation_stats AS (
    SELECT COUNT(*) AS recommendations
    FROM public.user_actions ua
    JOIN public.song_actions sa ON sa.action_id = ua.action_id
    WHERE ua.category = 6 AND ua.action_type = 'recommend'
), listening_stats AS (
    SELECT SUM(actual_count) AS actual_listenings,
           ROUND(100.0 * SUM(completed_count) / NULLIF(SUM(actual_count), 0), 2)
               AS completion_over_70_percent,
           ROUND(SUM(total_duration_seconds) / NULLIF(SUM(actual_count), 0), 2)
               AS avg_duration_seconds
    FROM public.source_listening_totals
    WHERE launch_source = 'recommendation'
), genre_counts AS (
    -- Три таблицы каталога + сводка прослушиваний; WHERE фильтрует источник,
    -- HAVING исключает жанры, у которых были лишь запуски с нулевой длительностью.
    SELECT g.genre_id, g.name, SUM(l.actual_count) AS listening_count
    FROM public.songs s
    JOIN public.song_genres sg ON sg.song_id = s.song_id
    JOIN public.genres g ON g.genre_id = sg.genre_id
    JOIN public.source_listening_totals l ON l.song_id = s.song_id
    WHERE l.launch_source = 'recommendation'
    GROUP BY g.genre_id, g.name
    HAVING SUM(l.actual_count) > 0
), top_genres AS (
    SELECT gc.name, gc.listening_count, gc.genre_id
    FROM genre_counts gc
    ORDER BY gc.listening_count DESC, gc.genre_id LIMIT 3
)
SELECT 'Рекомендация' AS "Источник запуска",
       rs.recommendations AS "Количество рекомендаций",
       COALESCE(ls.actual_listenings, 0) AS "Фактических прослушиваний",
       ls.completion_over_70_percent AS "Дослушано более 70% (%)",
       ls.avg_duration_seconds AS "Среднее время (сек.)",
       COALESCE((
           SELECT STRING_AGG(name || ' (' || listening_count || ')', ', '
                             ORDER BY listening_count DESC, genre_id)
           FROM top_genres
       ), 'Нет данных о жанрах') AS "Популярные жанры рекомендаций"
FROM recommendation_stats rs
CROSS JOIN listening_stats ls;


-- Запрос 5. Популярность исполнителей.
-- Средняя оценка — среднее всех пользовательских оценок песен исполнителя
-- (каждая оценка имеет одинаковый вес). Песни без оценок не включаются в среднее.
-- Добавление в плейлист — существующая пара (playlist_id, song_id), не история.
-- Рейтинг: число запусков, затем число подписчиков; равенство дает общее место.
WITH subscription_stats AS (
    SELECT artist_id, COUNT(*) AS subscribers
    FROM public.artist_subscriptions GROUP BY artist_id
), song_stats AS (
    SELECT artist_id, COUNT(*) AS released_songs
    FROM public.songs GROUP BY artist_id
), listening_stats AS (
    SELECT s.artist_id, SUM(l.play_count) AS total_listenings
    FROM public.songs s
    JOIN public.user_song_listening_totals l ON l.song_id = s.song_id
    GROUP BY s.artist_id
), rating_stats AS (
    SELECT s.artist_id, ROUND(AVG(r.score), 2) AS avg_rating
    FROM public.songs s JOIN public.ratings r ON r.song_id = s.song_id
    GROUP BY s.artist_id
), playlist_stats AS (
    SELECT s.artist_id, COUNT(*) AS playlist_additions
    FROM public.songs s JOIN public.playlist_songs ps ON ps.song_id = s.song_id
    GROUP BY s.artist_id
)
SELECT a.artist_id AS "Код исполнителя", a.nickname AS "Имя исполнителя",
       COALESCE(ss.subscribers, 0) AS "Подписчиков",
       COALESCE(st.released_songs, 0) AS "Выпущено треков",
       COALESCE(ls.total_listenings, 0) AS "Всего прослушиваний",
       rs.avg_rating AS "Средняя оценка", COALESCE(ps.playlist_additions, 0) AS "Добавлений в плейлисты",
       DENSE_RANK() OVER (
           ORDER BY COALESCE(ls.total_listenings, 0) DESC,
                    COALESCE(ss.subscribers, 0) DESC
       ) AS "Место в рейтинге"
FROM public.artists a
LEFT JOIN subscription_stats ss ON ss.artist_id = a.artist_id
LEFT JOIN song_stats st ON st.artist_id = a.artist_id
LEFT JOIN listening_stats ls ON ls.artist_id = a.artist_id
LEFT JOIN rating_stats rs ON rs.artist_id = a.artist_id
LEFT JOIN playlist_stats ps ON ps.artist_id = a.artist_id
ORDER BY "Место в рейтинге", a.artist_id;