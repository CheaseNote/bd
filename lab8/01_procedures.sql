BEGIN;
SET LOCAL lock_timeout = '3s';
ALTER TABLE public.playlists ADD COLUMN IF NOT EXISTS max_songs INTEGER;

CREATE OR REPLACE PROCEDURE public.lab8_add_song_naive(
    p_playlist_id BIGINT, p_song_id BIGINT
)
LANGUAGE plpgsql AS $$
DECLARE v_limit INTEGER; v_count BIGINT;
BEGIN
    SELECT max_songs INTO v_limit FROM public.playlists
    WHERE playlist_id=p_playlist_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Плейлист не найден'; END IF;
    IF v_limit IS NULL OR v_limit<=0 THEN RAISE EXCEPTION 'Не задан положительный лимит'; END IF;
    SELECT count(*) INTO v_count FROM public.playlist_songs
    WHERE playlist_id=p_playlist_id;
    IF v_count>=v_limit THEN RAISE EXCEPTION 'Лимит исчерпан'; END IF;

    PERFORM pg_sleep(10);
    INSERT INTO public.playlist_songs(playlist_id,song_id)
    VALUES(p_playlist_id,p_song_id);
END $$;

CREATE OR REPLACE PROCEDURE public.lab8_add_song_for_update(
    p_playlist_id BIGINT, p_song_id BIGINT
)
LANGUAGE plpgsql AS $$
DECLARE v_limit INTEGER; v_count BIGINT;
BEGIN
    IF current_setting('transaction_isolation')<>'read committed' THEN
        RAISE EXCEPTION 'Требуется READ COMMITTED' USING ERRCODE='25001';
    END IF;
    SELECT max_songs INTO v_limit FROM public.playlists
    WHERE playlist_id=p_playlist_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Плейлист не найден'; END IF;
    IF v_limit IS NULL OR v_limit<=0 THEN RAISE EXCEPTION 'Не задан положительный лимит'; END IF;
    SELECT count(*) INTO v_count FROM public.playlist_songs
    WHERE playlist_id=p_playlist_id;
    IF v_count>=v_limit THEN RAISE EXCEPTION 'Лимит исчерпан'; END IF;
    INSERT INTO public.playlist_songs(playlist_id,song_id)
    VALUES(p_playlist_id,p_song_id);
END $$;

CREATE OR REPLACE PROCEDURE public.lab8_add_song_advisory(
    p_playlist_id BIGINT, p_song_id BIGINT
)
LANGUAGE plpgsql AS $$
DECLARE v_limit INTEGER; v_count BIGINT;
BEGIN
    IF current_setting('transaction_isolation')<>'read committed' THEN
        RAISE EXCEPTION 'Требуется READ COMMITTED' USING ERRCODE='25001';
    END IF;
    IF p_playlist_id IS NULL OR p_playlist_id<=0 THEN
        RAISE EXCEPTION 'Нужен положительный playlist_id';
    END IF;
    PERFORM pg_advisory_xact_lock(-p_playlist_id);
    SELECT max_songs INTO v_limit FROM public.playlists
    WHERE playlist_id=p_playlist_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Плейлист не найден'; END IF;
    IF v_limit IS NULL OR v_limit<=0 THEN RAISE EXCEPTION 'Не задан положительный лимит'; END IF;
    SELECT count(*) INTO v_count FROM public.playlist_songs
    WHERE playlist_id=p_playlist_id;
    IF v_count>=v_limit THEN RAISE EXCEPTION 'Лимит исчерпан'; END IF;
    INSERT INTO public.playlist_songs(playlist_id,song_id)
    VALUES(p_playlist_id,p_song_id);
END $$;

CREATE OR REPLACE PROCEDURE public.lab8_add_two_playlists_ordered(
    p_playlist_a BIGINT,p_song_a BIGINT,p_playlist_b BIGINT,p_song_b BIGINT
)
LANGUAGE plpgsql AS $$
BEGIN
    IF current_setting('transaction_isolation')<>'read committed' THEN
        RAISE EXCEPTION 'Требуется READ COMMITTED' USING ERRCODE='25001';
    END IF;
    IF p_playlist_a IS NULL OR p_playlist_b IS NULL
       OR p_playlist_a<=0 OR p_playlist_b<=0 OR p_playlist_a=p_playlist_b THEN
        RAISE EXCEPTION 'Нужны два разных положительных playlist_id';
    END IF;
    PERFORM pg_advisory_xact_lock(-LEAST(p_playlist_a,p_playlist_b));
    PERFORM pg_advisory_xact_lock(-GREATEST(p_playlist_a,p_playlist_b));
    CALL public.lab8_add_song_advisory(p_playlist_a,p_song_a);
    CALL public.lab8_add_song_advisory(p_playlist_b,p_song_b);
END $$;
COMMIT;
