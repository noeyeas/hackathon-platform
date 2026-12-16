begin;
create extension if not exists pgtap with schema extensions;
select plan(8);
alter table projects disable row level security;


-- ========== 준비 (postgres 권한이라 RLS 무시) ==========
-- auth.users에 넣으면 가입 트리거(handle_new_user)가 public.users를 자동 생성
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000000a', 'leader-a@test.local'),
  ('00000000-0000-0000-0000-00000000000b', 'member-a@test.local'),
  ('00000000-0000-0000-0000-00000000000c', 'leader-b@test.local');

insert into teams (id, name) values
  ('10000000-0000-0000-0000-00000000000a', 'A팀'),
  ('10000000-0000-0000-0000-00000000000b', 'B팀');

insert into team_members (team_id, user_id, is_leader) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', true),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000b', false),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000c', true);

insert into projects (team_id, title, track) values
  ('10000000-0000-0000-0000-00000000000a', '원래 제목', 'etc');  -- track은 0063부터 필수

-- ========== 1. 제출 닫힘 + A팀 팀장 → 막혀야 함 ==========
update event_settings set project_submit_open = false where id = 1;
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-00000000000a"}';
update projects set title = '마감 후 수정' where team_id = '10000000-0000-0000-0000-00000000000a';
reset role;
select is((select title from projects where team_id = '10000000-0000-0000-0000-00000000000a'),
          '원래 제목', '1. 제출 닫힘: 팀장도 수정 불가');

-- ========== 2. 제출 열림 + A팀 팀원 → 막혀야 함 ==========
update event_settings set project_submit_open = true where id = 1;
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-00000000000b"}';
update projects set title = '팀원이 수정' where team_id = '10000000-0000-0000-0000-00000000000a';
reset role;
select is((select title from projects where team_id = '10000000-0000-0000-0000-00000000000a'),
          '원래 제목', '2. 팀원(팀장 아님)은 수정 불가');

-- ========== 3. 제출 열림 + B팀 팀장이 A팀 수정 → 막혀야 함 ==========
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-00000000000c"}';
update projects set title = '남의 팀 수정' where team_id = '10000000-0000-0000-0000-00000000000a';
reset role;
select is((select title from projects where team_id = '10000000-0000-0000-0000-00000000000a'),
          '원래 제목', '3. 다른 팀 팀장은 수정 불가');

-- ========== 4. 제출 열림 + A팀 팀장 → 되어야 함 ==========
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-00000000000a"}';
update projects set title = '정상 수정' where team_id = '10000000-0000-0000-0000-00000000000a';
reset role;
select is((select title from projects where team_id = '10000000-0000-0000-0000-00000000000a'),
          '정상 수정', '4. 열림 + 팀장은 수정 가능');

-- ========== 5. 참가자가 자기 role을 admin으로 (0024) ==========
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-0000-0000-00000000000a"}';
select throws_ok(
  $$ update users set role = 'admin' where id = '00000000-0000-0000-0000-00000000000a' $$,
  '42501', null, '5. 권한 상승 불가');

-- ========== 6. 참가자가 순위 뷰 조회 (0059) ==========
select throws_ok($$ select * from rankings $$, '42501', null, '6. 순위 뷰 조회 불가');

-- ========== 7, 8. 비로그인: 응원자는 막고 응원 수는 열기 (0036, 0037) ==========
set local role anon;
select throws_ok($$ select liker_key from project_likes $$, '42501', null, '7. 누가 응원했는지 조회 불가');
select lives_ok($$ select * from project_like_counts $$, '8. 응원 수 뷰는 열려 있어야 함');

reset role;
select * from finish();
rollback;
