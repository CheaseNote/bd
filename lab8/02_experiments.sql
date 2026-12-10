BEGIN;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM public.playlists WHERE playlist_id IN (800001,800002)) THEN
        RAISE EXCEPTION 'ID 800001/800002 уже заняты. Не выполнять подготовку повторно';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.users) THEN RAISE EXCEPTION 'Нет пользователей'; END IF;
    IF (SELECT count(*) FROM public.songs WHERE song_id BETWEEN 1 AND 120)<>120 THEN
        RAISE EXCEPTION 'Для этих примеров нужны существующие песни с ID 1..120';
    END IF;
END $$;
INSERT INTO public.playlists(playlist_id,user_id,title,max_songs)
OVERRIDING SYSTEM VALUE
SELECT 800001,min(user_id),'ЛР8: A',100 FROM public.users
UNION ALL
SELECT 800002,min(user_id),'ЛР8: B',100 FROM public.users;
INSERT INTO public.playlist_songs(playlist_id,song_id)
SELECT 800001,song_id FROM public.songs WHERE song_id BETWEEN 1 AND 99;
COMMIT;

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_song_naive(800001,100);
COMMIT;

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_song_naive(800001,101);

ROLLBACK;

SELECT p.playlist_id,p.max_songs,count(ps.song_id) AS actual_songs,
       count(ps.song_id)<=p.max_songs AS invariant_ok
FROM public.playlists p LEFT JOIN public.playlist_songs ps USING(playlist_id)
WHERE p.playlist_id IN (800001,800002)
GROUP BY p.playlist_id ORDER BY p.playlist_id;

BEGIN;
DO $$
BEGIN
    IF (SELECT count(*) FROM public.playlists
        WHERE (playlist_id=800001 AND title='ЛР8: A')
           OR (playlist_id=800002 AND title='ЛР8: B'))<>2 THEN
        RAISE EXCEPTION 'Тестовые плейлисты не найдены или изменены';
    END IF;
END $$;
DELETE FROM public.playlist_songs WHERE playlist_id IN (800001,800002);
UPDATE public.playlists SET max_songs=100 WHERE playlist_id IN (800001,800002);
INSERT INTO public.playlist_songs(playlist_id,song_id)
SELECT 800001,song_id FROM public.songs WHERE song_id BETWEEN 1 AND 99;
COMMIT;

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_song_naive(800001,100);

COMMIT;

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_song_naive(800001,101);
COMMIT;

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_song_for_update(800001,100);

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_song_for_update(800001,101);

BEGIN;
DELETE FROM public.playlist_songs WHERE playlist_id=800001
  AND EXISTS (SELECT 1 FROM public.playlists
              WHERE playlist_id=800001 AND title='ЛР8: A');
COMMIT;

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_song_for_update(800001,101);

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_song_for_update(800002,103);

CALL public.lab8_add_song_for_update(800002,102);

CALL public.lab8_add_song_for_update(800001,104);

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_two_playlists_ordered(800001,101,800002,102);

BEGIN ISOLATION LEVEL READ COMMITTED;
CALL public.lab8_add_two_playlists_ordered(800002,103,800001,104);

SELECT pid,wait_event_type,wait_event,pg_blocking_pids(pid),query
FROM pg_stat_activity
WHERE datname=current_database() AND pid<>pg_backend_pid()
  AND state<>'idle';
