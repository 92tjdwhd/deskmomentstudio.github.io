-- 귀로 — 앱 내 문의함 (2026-12-24)
--
-- 스튜디오 공용 Supabase 프로젝트(rsscukpbsiiyfgbdfups: 오늘하루·로또정석·한줄·하루타로·자미록)에
-- 귀로를 같은 방식으로 붙인다. 관리자 콘솔(deskmomentstudio.github.io/admin)이 읽는다.
--
-- 설계 원칙 (자미록 jamirok_feedback 과 동일):
--   * 로그인 없음. 설치 시 기기에서 만든 무작위 UUID 하나가 열쇠다(광고 ID·하드웨어 ID 아님).
--   * anon 은 문의 쓰기 + X-Device-Id 헤더가 일치하는 자기 글 읽기만. 답변은 admin_users 만.
--   * 문서 파일·제목·본문 전체는 어떤 칸에도 없다. 읽기 신고(kind = 'reading')는
--     사용자가 화면에서 확인한 문장과 앞뒤 한 문장만 context 에 담는다.
--
-- 되돌리는 법 (rollback):
--   alter publication supabase_realtime drop table public.gwiro_feedback;
--   drop table if exists public.gwiro_feedback;
--   drop function if exists public.gwiro_feedback_rate_limit();

create table if not exists public.gwiro_feedback (
  id           bigint generated always as identity primary key,
  device_id    uuid not null,
  -- general: 일반 문의 · reading: 읽기가 어색한 곳 신고
  kind         text not null default 'general' check (kind in ('general', 'reading')),
  message      text not null check (char_length(btrim(message)) between 5 and 2000),
  -- 읽기 신고의 종류: choppy(끊겨 읽음) · wrong(잘못 읽음) · order(순서) · skipped(빠뜨림) · other
  issue        text check (issue is null or issue ~ '^[a-z][a-z0-9_]{1,23}$'),
  -- 읽기 신고에 딸린 것: sentence, before, after, voice, speed, format
  context      jsonb check (context is null or pg_column_size(context) <= 8192),
  app_version  text check (app_version is null or char_length(app_version) <= 32),
  platform     text check (platform is null or platform in ('ios', 'android')),
  os_version   text check (os_version is null or char_length(os_version) <= 64),
  device_model text check (device_model is null or char_length(device_model) <= 64),
  reply        text,
  replied_at   timestamptz,
  created_at   timestamptz not null default now()
);

comment on table public.gwiro_feedback is
  '귀로 앱 내 문의·읽기 신고. anon 은 쓰기 + X-Device-Id 헤더가 일치하는 자기 글 읽기만. 답변은 관리자만 (2026-12-24).';

create index if not exists gwiro_feedback_device_created_idx on public.gwiro_feedback (device_id, created_at desc);
create index if not exists gwiro_feedback_created_idx        on public.gwiro_feedback (created_at desc);

alter table public.gwiro_feedback enable row level security;

drop policy if exists gwiro_feedback_anon_insert on public.gwiro_feedback;
create policy gwiro_feedback_anon_insert on public.gwiro_feedback
  for insert to anon
  with check (reply is null and replied_at is null);

drop policy if exists gwiro_feedback_select_own on public.gwiro_feedback;
create policy gwiro_feedback_select_own on public.gwiro_feedback
  for select to anon
  using (device_id::text = (current_setting('request.headers', true)::json ->> 'x-device-id'));

drop policy if exists gwiro_feedback_admin_select on public.gwiro_feedback;
create policy gwiro_feedback_admin_select on public.gwiro_feedback
  for select to authenticated
  using (exists (select 1 from public.admin_users au where au.user_id = auth.uid()));

drop policy if exists gwiro_feedback_admin_update on public.gwiro_feedback;
create policy gwiro_feedback_admin_update on public.gwiro_feedback
  for update to authenticated
  using (exists (select 1 from public.admin_users au where au.user_id = auth.uid()))
  with check (exists (select 1 from public.admin_users au where au.user_id = auth.uid()));

grant insert, select on public.gwiro_feedback to anon;
grant select, update on public.gwiro_feedback to authenticated;

-- 도배 방지: 한 기기 1분 3건, 하루 20건
create or replace function public.gwiro_feedback_rate_limit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if (select count(*) from public.gwiro_feedback
       where device_id = new.device_id and created_at > now() - interval '1 minute') >= 3
     or (select count(*) from public.gwiro_feedback
          where device_id = new.device_id and created_at > now() - interval '1 day') >= 20
  then
    raise exception 'gwiro_feedback rate limit exceeded' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

drop trigger if exists gwiro_feedback_rate_limit on public.gwiro_feedback;
create trigger gwiro_feedback_rate_limit
  before insert on public.gwiro_feedback
  for each row execute function public.gwiro_feedback_rate_limit();

-- 관리자 콘솔 실시간 반영
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'gwiro_feedback'
  ) then
    alter publication supabase_realtime add table public.gwiro_feedback;
  end if;
end $$;


-- 귀로 — 익명 사용 기록과 관리자 콘솔 지표 (2026-12-26)
--
-- 스튜디오 공용 Supabase 프로젝트(rsscukpbsiiyfgbdfups)에 자미록(jamirok_events)과 같은 방식으로 붙인다.
-- 관리자 콘솔(deskmomentstudio.github.io/admin)의 귀로 탭이 아래 함수를 읽는다.
-- 이 파일은 여러 번 실행해도 된다(멱등).
--
-- 설계 원칙:
--   * 로그인 없음. 설치 시 기기에서 만든 무작위 UUID 하나로 센다(광고 ID·하드웨어 ID 아님).
--     문의함(gwiro_feedback)과 같은 식별자다.
--   * 이벤트는 anon INSERT 전용이다(SELECT 정책 없음). 읽는 것은 admin_users 만, 함수로만.
--   * 문서 파일·제목·본문은 어떤 칸에도 없다. surface 는 형식(pdf, txt, paste, sample),
--     음성 엔진(system, supertonic), 실패한 까닭 같은 짧은 구분 값이다.
--   * 이벤트 종류는 CHECK 목록 대신 이름 규칙만 강제한다(앱이 새 이름을 더해도 서버를 안 고친다).
--     앱이 쓰는 이름은 lib/features/analytics/analytics.dart 의 AnalyticsEvents.
--
-- 되돌리는 법 (rollback):
--   drop function if exists public.admin_gw_surfaces(int);
--   drop function if exists public.admin_gw_funnel(int);
--   drop function if exists public.admin_gw_top_events(int);
--   drop function if exists public.admin_gw_daily(int);
--   drop table if exists public.gwiro_events;

-- ── 1. gwiro_events ──────────────────────────────────────────────────────
create table if not exists public.gwiro_events (
  id          bigint generated always as identity primary key,
  device_id   uuid not null,
  event_type  text not null check (event_type ~ '^[a-z][a-z0-9_]{1,39}$'),
  surface     text check (surface is null or char_length(surface) <= 64),
  -- listen: 들은 시간(초). 하루치(86400)를 넘는 값은 받지 않는다.
  value       int check (value is null or value between 0 and 86400),
  app_version text check (app_version is null or char_length(app_version) <= 32),
  platform    text check (platform is null or platform in ('ios', 'android')),
  created_at  timestamptz not null default now()
);

comment on table public.gwiro_events is
  '귀로 익명 사용 기록 — anon insert 전용, 문서 내용·개인정보 없음(설치 시 만든 무작위 UUID). 2026-12-26';

create index if not exists gwiro_events_created_idx on public.gwiro_events (created_at desc);
create index if not exists gwiro_events_type_idx    on public.gwiro_events (event_type, created_at desc);
create index if not exists gwiro_events_device_idx  on public.gwiro_events (device_id, created_at desc);

alter table public.gwiro_events enable row level security;

drop policy if exists gwiro_events_anon_insert on public.gwiro_events;
create policy gwiro_events_anon_insert on public.gwiro_events
  for insert to anon with check (true);

grant insert on public.gwiro_events to anon;

-- ── 2. 관리자 콘솔 지표 (admin_users 만) ────────────────────────────────
-- 일별(한국 시간): 전체 이벤트 · DAU(기기 수) · 새 기기 · 앱 열기 · 문서 가져오기 ·
--                  재생 시작 · 들은 시간(분) · 보상형 광고 시청 완료
-- 새 기기 = 그날 처음 기록이 생긴 기기. 표 전체에서 첫 기록을 찾는다.
drop function if exists public.admin_gw_daily(int);
create function public.admin_gw_daily(p_days int default 14)
returns table(day date, events bigint, dau bigint, new_devices bigint, opens bigint,
              imports bigint, plays bigint, listen_minutes bigint, rewards bigint)
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not exists (select 1 from public.admin_users au where au.user_id = auth.uid()) then
    raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  return query
  with days as (
    select generate_series((now() at time zone 'Asia/Seoul')::date - (p_days - 1),
                           (now() at time zone 'Asia/Seoul')::date, '1 day')::date as d
  ),
  ev as (
    select (e.created_at at time zone 'Asia/Seoul')::date as d, e.event_type, e.device_id, e.value
      from public.gwiro_events e
     where e.created_at > now() - ((p_days + 1) || ' days')::interval
  ),
  firsts as (
    select (min(e.created_at) at time zone 'Asia/Seoul')::date as d
      from public.gwiro_events e
     group by e.device_id
  )
  select days.d,
         (select count(*) from ev where ev.d = days.d),
         (select count(distinct ev.device_id) from ev where ev.d = days.d),
         (select count(*) from firsts where firsts.d = days.d),
         (select count(*) from ev where ev.d = days.d and ev.event_type = 'app_open'),
         (select count(*) from ev where ev.d = days.d and ev.event_type = 'doc_import'),
         (select count(*) from ev where ev.d = days.d and ev.event_type = 'play_start'),
         (select coalesce(sum(ev.value), 0) / 60 from ev
           where ev.d = days.d and ev.event_type = 'listen')::bigint,
         (select count(*) from ev where ev.d = days.d and ev.event_type = 'reward_earned')
    from days order by days.d;
end; $$;

-- 이벤트 종류별 건수 + 기기 수
create or replace function public.admin_gw_top_events(p_days int default 14)
returns table(event text, cnt bigint, devices bigint)
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not exists (select 1 from public.admin_users au where au.user_id = auth.uid()) then
    raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  return query
  select e.event_type, count(*), count(distinct e.device_id)
    from public.gwiro_events e
   where e.created_at > now() - (p_days || ' days')::interval
   group by e.event_type order by count(*) desc limit 30;
end; $$;

-- 퍼널(기기 수 기준): 열기 → 가져오기 → 재생 → 자연 음성 받기 → 끝까지 듣기 → 광고 숨기기
create or replace function public.admin_gw_funnel(p_days int default 14)
returns table(step text, ord int, devices bigint)
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not exists (select 1 from public.admin_users au where au.user_id = auth.uid()) then
    raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  return query
  with steps(step, ord) as (values
    ('app_open', 1), ('doc_import', 2), ('play_start', 3),
    ('model_download_start', 4), ('model_download_done', 5),
    ('doc_finished', 6), ('reward_tap', 7), ('reward_earned', 8), ('feedback_sent', 9))
  select s.step, s.ord, count(distinct e.device_id)
    from steps s
    left join public.gwiro_events e
      on e.event_type = s.step and e.created_at > now() - (p_days || ' days')::interval
   group by s.step, s.ord order by s.ord;
end; $$;

-- 구분 값별 분해 (가져온 형식 · 음성 엔진 · 실패한 까닭 …). total 은 value 합(listen 이면 초).
drop function if exists public.admin_gw_surfaces(int);
create function public.admin_gw_surfaces(p_days int default 14)
returns table(event text, surface text, cnt bigint, devices bigint, total bigint)
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not exists (select 1 from public.admin_users au where au.user_id = auth.uid()) then
    raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  return query
  select e.event_type, e.surface, count(*), count(distinct e.device_id),
         coalesce(sum(e.value), 0)::bigint
    from public.gwiro_events e
   where e.created_at > now() - (p_days || ' days')::interval and e.surface is not null
   group by e.event_type, e.surface order by e.event_type, count(*) desc limit 120;
end; $$;

revoke execute on function public.admin_gw_daily(int), public.admin_gw_top_events(int),
  public.admin_gw_funnel(int), public.admin_gw_surfaces(int) from public, anon;
grant execute on function public.admin_gw_daily(int), public.admin_gw_top_events(int),
  public.admin_gw_funnel(int), public.admin_gw_surfaces(int) to authenticated;
