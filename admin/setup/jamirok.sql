-- 자미록 (jamirok) — 어드민 콘솔 연결 (rsscukpbsiiyfgbdfups 프로젝트, 멱등). 원본: jamirok 저장소 supabase/migrations/0001. 이 파일 전체를 SQL Editor 에서 Run.
--
-- 스튜디오 공용 Supabase 프로젝트(rsscukpbsiiyfgbdfups: 오늘하루·로또정석·한줄·하루타로)에
-- 자미록을 같은 방식으로 붙인다. 관리자 콘솔(deskmomentstudio.github.io/admin)이 읽는다.
--
-- 설계 원칙 (한줄 0011 · 로또정석 lotto_feedback 과 동일):
--   * 로그인 없음. 설치 시 기기에서 만든 무작위 UUID 하나가 열쇠다(광고 ID·하드웨어 ID 아님).
--   * anon 은 문의 쓰기 + X-Device-Id 헤더가 일치하는 자기 글 읽기만. 답변은 admin_users 만.
--   * 이벤트는 anon INSERT 전용(SELECT 정책 없음). 생년월일 등 명반 정보는 어떤 칸에도 없다.
--   * 이벤트 종류는 CHECK 목록 대신 정규식으로만 묶는다 — 한줄에서 CHECK 가 신규 타입을
--     막아 앱을 못 바꾼 적이 있어서(hj_events 동결), 여기서는 이름 규칙만 강제한다.
--
-- 되돌리는 법 (rollback):
--   drop function if exists public.admin_jm_surfaces(int);
--   drop function if exists public.admin_jm_funnel(int);
--   drop function if exists public.admin_jm_top_events(int);
--   drop function if exists public.admin_jm_daily(int);
--   alter publication supabase_realtime drop table public.jamirok_feedback;
--   drop table if exists public.jamirok_feedback;
--   drop function if exists public.jamirok_feedback_rate_limit();
--   drop table if exists public.jamirok_events;

-- ── 1. jamirok_events ────────────────────────────────────────────────────
create table if not exists public.jamirok_events (
  id          bigint generated always as identity primary key,
  device_id   uuid not null,
  event_type  text not null check (event_type ~ '^[a-z][a-z0-9_]{1,39}$'),
  -- 같은 이벤트가 여러 자리에서 날 때 어디였는지 (궁 이름, AI 종류, 배너 표면 …)
  surface     text check (surface is null or char_length(surface) <= 64),
  value       int,
  app_version text check (app_version is null or char_length(app_version) <= 32),
  platform    text check (platform is null or platform in ('ios', 'android')),
  created_at  timestamptz not null default now()
);

comment on table public.jamirok_events is
  '자미록 익명 이벤트 — anon insert 전용, 개인정보 없음(설치 시 만든 무작위 UUID). 2026-11-11';

create index if not exists jamirok_events_created_idx on public.jamirok_events (created_at desc);
create index if not exists jamirok_events_type_idx    on public.jamirok_events (event_type, created_at desc);
create index if not exists jamirok_events_device_idx  on public.jamirok_events (device_id, created_at desc);

alter table public.jamirok_events enable row level security;

drop policy if exists jamirok_events_anon_insert on public.jamirok_events;
create policy jamirok_events_anon_insert on public.jamirok_events
  for insert to anon with check (true);

grant insert on public.jamirok_events to anon;

-- ── 2. jamirok_feedback ──────────────────────────────────────────────────
create table if not exists public.jamirok_feedback (
  id           bigint generated always as identity primary key,
  device_id    uuid not null,
  message      text not null check (char_length(btrim(message)) between 5 and 2000),
  app_version  text check (app_version is null or char_length(app_version) <= 32),
  platform     text check (platform is null or platform in ('ios', 'android')),
  os_version   text check (os_version is null or char_length(os_version) <= 64),
  device_model text check (device_model is null or char_length(device_model) <= 64),
  reply        text,
  replied_at   timestamptz,
  created_at   timestamptz not null default now()
);

comment on table public.jamirok_feedback is
  '자미록 앱 내 문의. anon 은 쓰기 + X-Device-Id 헤더가 일치하는 자기 글 읽기만. 답변은 관리자만 (2026-11-11).';

create index if not exists jamirok_feedback_device_created_idx on public.jamirok_feedback (device_id, created_at desc);
create index if not exists jamirok_feedback_created_idx        on public.jamirok_feedback (created_at desc);

alter table public.jamirok_feedback enable row level security;

drop policy if exists jamirok_feedback_anon_insert on public.jamirok_feedback;
create policy jamirok_feedback_anon_insert on public.jamirok_feedback
  for insert to anon
  with check (reply is null and replied_at is null);

drop policy if exists jamirok_feedback_select_own on public.jamirok_feedback;
create policy jamirok_feedback_select_own on public.jamirok_feedback
  for select to anon
  using (device_id::text = (current_setting('request.headers', true)::json ->> 'x-device-id'));

drop policy if exists jamirok_feedback_admin_select on public.jamirok_feedback;
create policy jamirok_feedback_admin_select on public.jamirok_feedback
  for select to authenticated
  using (exists (select 1 from public.admin_users au where au.user_id = auth.uid()));

drop policy if exists jamirok_feedback_admin_update on public.jamirok_feedback;
create policy jamirok_feedback_admin_update on public.jamirok_feedback
  for update to authenticated
  using (exists (select 1 from public.admin_users au where au.user_id = auth.uid()))
  with check (exists (select 1 from public.admin_users au where au.user_id = auth.uid()));

grant insert, select on public.jamirok_feedback to anon;
grant select, update on public.jamirok_feedback to authenticated;

-- 도배 방지: 한 기기 1분 3건, 하루 20건
create or replace function public.jamirok_feedback_rate_limit()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if (select count(*) from public.jamirok_feedback
       where device_id = new.device_id and created_at > now() - interval '1 minute') >= 3
     or (select count(*) from public.jamirok_feedback
          where device_id = new.device_id and created_at > now() - interval '1 day') >= 20
  then
    raise exception 'jamirok_feedback rate limit exceeded' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

drop trigger if exists jamirok_feedback_rate_limit on public.jamirok_feedback;
create trigger jamirok_feedback_rate_limit
  before insert on public.jamirok_feedback
  for each row execute function public.jamirok_feedback_rate_limit();

-- 관리자 콘솔 실시간 반영
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'jamirok_feedback'
  ) then
    alter publication supabase_realtime add table public.jamirok_feedback;
  end if;
end $$;

-- ── 3. 관리자 콘솔 지표 RPC (admin_users 화이트리스트만) ────────────────
-- 일별: 전체 이벤트 · DAU(기기 수) · 앱 실행 · 명반 조회 · AI 질문 열기 · 깊은 풀이 해금
create or replace function public.admin_jm_daily(p_days int default 14)
returns table(day date, events bigint, dau bigint, opens bigint, charts bigint, prompts bigint, unlocks bigint)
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
    select (e.created_at at time zone 'Asia/Seoul')::date as d, e.event_type, e.device_id
      from public.jamirok_events e
     where e.created_at > now() - (p_days || ' days')::interval
  )
  select days.d,
         (select count(*) from ev where ev.d = days.d),
         (select count(distinct ev.device_id) from ev where ev.d = days.d),
         (select count(*) from ev where ev.d = days.d and ev.event_type = 'app_open'),
         (select count(*) from ev where ev.d = days.d and ev.event_type = 'chart_view'),
         (select count(*) from ev where ev.d = days.d and ev.event_type = 'prompt_open'),
         (select count(*) from ev where ev.d = days.d and ev.event_type = 'deep_unlock_earned')
    from days order by days.d;
end; $$;

-- 이벤트 종류별 건수 + 기기 수
create or replace function public.admin_jm_top_events(p_days int default 14)
returns table(event text, cnt bigint, devices bigint)
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not exists (select 1 from public.admin_users au where au.user_id = auth.uid()) then
    raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  return query
  select e.event_type, count(*), count(distinct e.device_id)
    from public.jamirok_events e
   where e.created_at > now() - (p_days || ' days')::interval
   group by e.event_type order by count(*) desc limit 30;
end; $$;

-- 퍼널(기기 수 기준): 실행 → 명반 → 궁 상세 → 깊은 풀이 제안/해금 · AI 질문 제안/보상/열기
create or replace function public.admin_jm_funnel(p_days int default 14)
returns table(step text, ord int, devices bigint)
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not exists (select 1 from public.admin_users au where au.user_id = auth.uid()) then
    raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  return query
  with steps(step, ord) as (values
    ('app_open', 1), ('chart_view', 2), ('palace_view', 3),
    ('deep_offer_view', 4), ('deep_unlock_earned', 5),
    ('prompt_offer_view', 6), ('prompt_earned', 7), ('prompt_open', 8), ('feedback_sent', 9))
  select s.step, s.ord, count(distinct e.device_id)
    from steps s
    left join public.jamirok_events e
      on e.event_type = s.step and e.created_at > now() - (p_days || ' days')::interval
   group by s.step, s.ord order by s.ord;
end; $$;

-- 표면별 분해 (AI 종류 · 배너 표면 · 궁 이름 …)
create or replace function public.admin_jm_surfaces(p_days int default 14)
returns table(event text, surface text, cnt bigint, devices bigint)
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not exists (select 1 from public.admin_users au where au.user_id = auth.uid()) then
    raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  return query
  select e.event_type, e.surface, count(*), count(distinct e.device_id)
    from public.jamirok_events e
   where e.created_at > now() - (p_days || ' days')::interval and e.surface is not null
   group by e.event_type, e.surface order by e.event_type, count(*) desc limit 120;
end; $$;

revoke execute on function public.admin_jm_daily(int), public.admin_jm_top_events(int),
  public.admin_jm_funnel(int), public.admin_jm_surfaces(int) from public, anon;
grant execute on function public.admin_jm_daily(int), public.admin_jm_top_events(int),
  public.admin_jm_funnel(int), public.admin_jm_surfaces(int) to authenticated;
