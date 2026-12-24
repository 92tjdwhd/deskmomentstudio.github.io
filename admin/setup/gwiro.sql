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
