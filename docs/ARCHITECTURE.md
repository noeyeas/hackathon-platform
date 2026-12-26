# 🧭 아키텍처 · 코드 읽기 가이드

> 프로젝트 개요, 점수 산정 공식, 보안 트러블슈팅 9건, 실행 방법은 [DEVELOPMENT.md](DEVELOPMENT.md)에 있습니다.
> 이 문서는 **요청 하나가 코드에서 실제로 어떻게 흐르는지**와 **왜 그렇게 만들었는지**를 파일 단위로 따라갑니다.
> 각 항목의 파일 경로를 열어 옆에 두고 읽는 것을 기준으로 썼습니다.

---

## 1. 요청 경로와 방어선 3겹

브라우저 → `proxy.ts` (세션 갱신, admin 차단) → `page.tsx` (Server Component가 DB 조회) → `ActionForm` (Client, 폼 제출) → `actions.ts` (Server Action 검증) → Supabase (RLS 최종 검사) → `revalidatePath` / `updateTag` (캐시 무효화)

검사는 세 군데에서 일어나지만, 셋의 역할은 다릅니다.

| 방어선 | 파일 | 맡은 일 | 이것만 있으면 생기는 구멍 |
| :--- | :--- | :--- | :--- |
| ① proxy | `src/proxy.ts`, `src/lib/authGate.ts` | 세션 쿠키조차 없는 `/admin` 요청을 **렌더 전에** 끊음 | 쿠키 유무만 보므로 운영진 판정은 못 함 |
| ② Server Action | 각 페이지의 `actions.ts` | 규칙 검사 + **사람이 읽을 수 있는 에러 문구** | anon 키로 REST를 직접 부르면 거치지 않음 |
| ③ RLS · 컬럼 GRANT · 뷰 | `supabase/migrations/` | **최종 방어선.** 어떤 경로로 와도 DB가 거부 | 없음 (단, 거부 시 영어 원문 에러) |

**전제: anon 키는 공개 값입니다.** 브라우저 번들에 들어 있으므로 누구나 Next 서버를 거치지 않고 Supabase REST를 직접 호출할 수 있습니다. 그래서 ①②는 우회될 수 있다고 가정하고, 보안 판단은 ③에 둡니다. ①은 아래 흐름 A의 병렬 렌더 문제 하나를, ②는 사용자 경험을 맡습니다.

---

## 2. Supabase 클라이언트 4종

파일: `src/lib/supabase/server.ts`, `src/lib/supabase/client.ts`

| 함수 | 키 | 쿠키 | RLS | 쓰는 곳 |
| :--- | :--- | :--- | :--- | :--- |
| `createClient()` (server) | anon | 요청 쿠키의 세션 | 적용 | 로그인 사용자 **본인 권한**으로 읽고 쓰기 (예: `saveProject`의 `projects` upsert) |
| `createPublicClient()` | anon | 없음 | 적용 | 누가 봐도 같은 공용 데이터. 요청에 묶이지 않아 `unstable_cache` 안에서 사용 |
| `createAdminClient()` | service role | 없음 | **우회** | 운영 액션, 썸네일 업로드, 조회수 RPC, 상호평가 저장, 순위 조회. **서버 전용** |
| `createClient()` (client) | anon | 브라우저 | 적용 | 구글 OAuth, 매직링크 요청 버튼 |

**규칙 두 가지**

1. **service role을 꺼내기 전에 신분부터 확인합니다.** RLS를 통과하는 게 아니라 무시하므로, 운영 액션은 전부 `requireAdmin()` → `createAdminClient()` 순서입니다 (`src/app/admin/actions.ts`). `requireAdmin()`(`src/lib/auth.ts`)은 React `cache()`로 감싸 한 요청 안에서 레이아웃과 페이지가 각각 불러도 조회는 한 번만 합니다.
2. **공용 캐시 안에서는 쿠키를 싣지 않습니다.** 캐시는 모든 방문자가 공유하므로, 그 안에서 특정 사용자의 세션으로 조회하면 첫 요청자의 권한으로 만든 결과가 모두에게 나갑니다. 그래서 쿠키 없는 `createPublicClient()`를 따로 둡니다.

---

## 3. 핵심 흐름 5개

### 흐름 A. 로그인 → 팀장 자동 연결

`login/page.tsx` → `auth/callback/route.ts` → `proxy.ts` → `lib/linkLeader.ts`

| 단계 | 파일 | 포인트 |
| :--- | :--- | :--- |
| 로그인 | `src/app/login/page.tsx` | 구글 OAuth와 매직링크 두 가지뿐. **둘 다 메일함 소유를 증명**합니다 |
| 콜백 | `src/app/auth/callback/route.ts` | `?next=`는 `/`로 시작하고 `//`·`/\`로 시작하지 않는 **내부 경로만** 허용, 아니면 `/team`. 오픈 리다이렉트 방지 |
| 렌더 전 차단 | `src/proxy.ts`, `src/lib/authGate.ts` | Next는 레이아웃과 페이지를 **나란히 렌더**하므로, 레이아웃의 `redirect()`만으로는 페이지가 이미 service role로 조회한 데이터가 HTML에 실려 나갈 수 있습니다. 세션 쿠키가 없는 `/admin` 요청은 렌더 전에 끊습니다 |
| 경로 판정 | `isAdminPath()` | `=== "/admin"` 또는 `startsWith("/admin/")`. `startsWith("/admin")`만 쓰면 `/administrators`까지 잡힙니다 (`test/authGate.test.mjs`) |
| 세션 갱신 | `src/lib/supabase/middleware.ts` | 매 요청 `getClaims()`로 JWT 서명을 공개키로 로컬 검증해 Auth 서버 왕복을 없앴습니다. 손상된 쿠키 예외는 try/catch로 삼켜 사이트 전체 500을 막습니다. 세션 쿠키가 없는 방문자는 Supabase 클라이언트 생성 자체를 건너뜁니다 |
| 팀장 연결 | `src/lib/linkLeader.ts` | 운영진이 등록한 `teams.leader_email`과 로그인 이메일(소문자)이 같으면 팀장으로 연결 |

**팀장 연결은 멱등입니다.** 이미 소속이 있거나 팀에 팀장이 있으면 아무것도 하지 않으므로 Nav, team, vote, mypage 어디서 불러도 안전합니다. 동시에 두 요청이 들어와도 `team_members.user_id` UNIQUE가 중복 행을 막습니다.

**전제가 깨지는 조건:** 이 로직은 "이메일 문자열이 같으면 그 사람"에 기댑니다. 비밀번호 가입을 열면 남의 이메일로 가입해 팀장이 될 수 있으므로, 로그인 수단을 늘릴 때는 `email_confirmed_at` 확인을 추가해야 합니다 (코드 주석에 명시).

### 흐름 B. 프로젝트 제출 (앱 + DB 두 겹)

`submit/page.tsx` → `ProjectForm` + `ActionForm` → `saveProject()` → `projects` upsert (RLS `projects_write`) → 캐시 무효화

**`saveProject()` 검사 순서** (`src/app/submit/actions.ts`)

| # | 검사 | 이유 |
| :---: | :--- | :--- |
| 1 | `getUser()` | 쓰기 경로는 Auth 서버로 확인 |
| 2 | `canSubmitProject(project_submit_open)` | 심사 중에 제출물이 바뀌면 채점 근거가 흔들림 |
| 3 | 팀 소속 + `is_leader` | 제출은 팀장만 |
| 4 | 썸네일 MIME·크기 (PNG/JPG/WEBP/GIF, 4MB) | 업로드는 service role로 `thumbnails` 버킷에 |
| 5 | 제목·주제·GitHub 링크 필수 | `<select required>`는 서버 액션 직접 호출로 우회됨 |
| 6 | 링크 4종이 `http(s)://`로 시작 | `javascript:` 링크 저장형 XSS 차단. `type="url"`도 우회되므로 서버에서 재검증 |
| 7 | `upsert(payload, { onConflict: "team_id" })` | 팀당 1개. 사용자 클라이언트로 쓰므로 **RLS가 한 번 더 검사** |

**DB 쪽 방어:** `projects_write` 정책은 `0033_submit_deadline.sql`에 있고, 조건은 `submit_open() and (로그인 사용자가 그 팀의 팀장)`입니다. `using`은 건드릴 수 있는 기존 행을, `with check`는 결과 행을 검사해 `team_id`를 남의 팀으로 바꿔 넣는 것도 막습니다. 운영진은 service role이라 마감 후에도 수정할 수 있습니다.

**마감 시각 → 스위치 (0046):** 처음엔 `submit_deadline` 시각으로 잠갔지만, 발표가 밀리거나 한 팀만 늦게 받는 일이 생길 때마다 SQL로 시각을 고쳐야 했습니다. 0046에서 `submit_open()`이 `event_settings.project_submit_open` 토글을 읽도록 바꾸고, 앱의 `canSubmitProject()`도 같은 값을 읽게 해 **앱과 DB 규칙이 어긋날 여지를 없앴습니다.** 안 쓰게 된 시각 컬럼은 삭제했습니다 ("아무도 읽지 않는 컬럼"이 0033의 원인이었기 때문).

**전송 전 크기 검사:** Vercel은 요청 본문을 4.5MB에서 끊습니다. 그보다 큰 요청은 서버 액션이 실행되기 전에 413으로 끝나 사용자에게 이유가 전달되지 않습니다. 그래서 `ActionForm`이 보내기 전에 파일 크기를 먼저 검사하고, 예외(413·네트워크 단절)도 catch해 "전송 실패" 문구를 띄웁니다. 같은 한도를 서버 검증, 전송 전 검증, 안내 문구, 버킷 설정 네 곳이 쓰므로 `src/lib/upload.ts`에 모았습니다.

**저장 후:** `revalidatePath("/submit")`, `revalidatePath("/gallery")`로 페이지를, `updateTag("gallery")`로 30초 캐시를 즉시 비웁니다. 브라우저에서는 `ActionForm`이 성공 시 `router.refresh()`를 부릅니다.

### 흐름 C. 팀 상호평가 저장

`src/app/vote/actions.ts` → `saveTeamScores()`

| # | 검사 | 이유 |
| :---: | :--- | :--- |
| 1 | 로그인 | |
| 2 | `voting_open` | 평가 기간에만 |
| 3 | `finalistsLocked()` | 주민투표 시작 후 진출팀이 바뀌지 않게 (아래) |
| 4 | 팀 소속 + 팀장 | |
| 5 | 내 팀이 `withdrawn`인가 | rankings의 `team_norm`은 평가하는 팀의 기권 여부를 거르지 않으므로 저장 단계에서 막음 |
| 6 | 대상이 자기 팀인가 | 자기 팀 채점 금지 |
| 7 | `clampScore()` | 0~만점 정수. `Math.max(0, NaN)`은 NaN이라 `Number.isFinite`로 먼저 걸러야 NOT NULL 위반으로 저장 전체가 실패하지 않음 (`test/scoring.test.mjs`) |
| 8 | upsert `(project_id, voter_team_id, criteria_id)` | 다시 채점하면 덮어쓰기 |

**점수 잠금** (`src/lib/scoreLock.ts`): 진출팀(`is_finalist`)은 저장된 명단이 아니라 rankings 뷰가 볼 때마다 다시 계산합니다. 주민투표 도중 1차 점수가 바뀌면 이미 받은 표가 탈락팀에 들어간 셈이 되므로, **"주민투표 열림 OR 표가 1장 이상"**이면 채점표·발표·불참·가중치·상호평가 입력을 서버에서 잠급니다. 전시가 여러 날이라 밤에 투표를 닫아도 잠금이 풀리지 않도록 표 존재 여부를 함께 봅니다.

### 흐름 D. 점수 입력 → 순위 계산 → 결과 공개

`/admin/scoring` → `setJudgeSheetScore()` → `judge_sheets` → `rankings` 뷰 → `setResultsPublic()` → `/results`

- **운영 액션 공통 패턴:** `requireAdmin()` → `createAdminClient()` → 쓰기 → `revalidatePath` / `updateTag`. 에러는 일반 사용자 액션에서 `safeError`(안전한 한국어 문구, 원문은 서버 로그), 운영 액션에서 `adminError`(원문 그대로)로 나눕니다 (`src/lib/actionError.ts`). 당일 운영진에게는 `duplicate key ...` 원문이 더 쓸모 있기 때문입니다.
- **단계 하나로 사이트 전체 제어:** `event_settings.phase`가 `signup → team_building → building → submitted → voting → closed`로 바뀌면 화면이 따라 바뀝니다. 결과 공개도 별도 테이블 없이 `setResultsPublic(true)`가 phase를 `closed`로 바꾸는 것입니다.
- **순위 규칙은 한 곳에만:** 운영 화면, 결과 페이지, 수상 배지가 같은 값을 보도록 rankings 뷰 하나에 규칙을 둡니다. 뷰는 `revoke select ... from anon, authenticated`로 service role 전용입니다.

**rankings 뷰의 CTE 단계** (`0059_paper_only_judging.sql`)

| CTE | 하는 일 |
| :--- | :--- |
| `sheets` | 팀별 종이 채점표 평균. **입력된 장수로만** 나눔 (빈칸을 0점으로 치면 억울하게 깎임) |
| `judge_norm` | 심사 = 채점표 평균(0~90) + 발표(0~5) + `greatest(5 − 불참, 0)`. 기권 팀 제외 |
| `team_norm` | 상호평가 = 받은 점수 합 / 만점 합 × 100 |
| `audience_cnt`, `cfg` | 팀별 주민 표 수, 가중치와 진출 팀 수 |
| `stage1` | 1차 = (심사·w_judge + 상호·w_team) / (w_judge + w_team). 만점을 100으로 되돌림 |
| `ranked` | `row_number()`로 1차 순위. 동점은 1차 → 심사 → 상호 → id 순 |
| `top_votes`, `scored` | 진출팀만 주민표(진출팀 최다 득표 = 100점)를 합산, 비진출팀은 1차 점수 그대로 |

진출 여부는 1차 점수로만 정해지므로 **주민표가 아무리 많아도 1차 선정을 뒤집지 못합니다.** 이 성질은 `test/rankings.test.mjs`가 고정합니다. 이 뷰는 운영 중 규칙이 바뀔 때마다 다시 만들어져 0001부터 0059까지 13개 마이그레이션에 정의가 남아 있습니다.

**실제 대회와 코드의 차이:** 전시 주민투표는 QR 투표권 대신 현장 코인 투표로 진행했고, 최종 점수는 외부 집계 시트에서 확정했습니다. 확정값은 `src/lib/finalScores.ts`, `src/lib/awards.ts`에 고정해 결과 페이지와 수상 배지에 씁니다 ([DEVELOPMENT.md 6장](DEVELOPMENT.md#실제-2026-대회의-최종-점수)).

### 흐름 E. 갤러리: 캐싱, 조회수, 응원

**30초 공용 캐시** (`src/lib/galleryData.ts`)

- 전시 때 관객이 QR로 몰려오면 방문마다 DB 왕복이 3번씩 나갑니다. 셋 다 방문자와 무관한 공용 데이터라 `unstable_cache`(태그 `gallery`, 30초)로 DB 부하를 평평하게 했습니다. 캐시 안에서는 `createPublicClient()`를 씁니다.
- 제출·기권·결과 공개처럼 바로 보여야 하는 변경은 `updateTag("gallery")`로 즉시 무효화합니다.
- 무작위 정렬 시드는 방문자마다 달라야 하므로 캐시 밖(쿠키 `gallery_seed`, `middleware.ts`에서 발급)에 둡니다. 캐시는 정렬 전 원본만 담습니다.

**조회수 중복 방지** (`src/components/ViewPing.tsx`, `src/app/gallery/actions.ts`, `src/lib/viewerHash.ts`)

1. 상세 페이지가 마운트될 때 클라이언트에서 한 번만 `pingView()`. 서버 렌더마다 올리면 `router.refresh()`마다 유령 조회가 쌓입니다.
2. 쿠키 `vw_<id>`가 있으면 DB까지 가지 않고 종료. **빠른 관문일 뿐 판정 근거가 아닙니다.**
3. 방문자 해시 = `sha256(서버 비밀값 | 로그인이면 user id, 아니면 IP + User-Agent)`. IP는 `x-forwarded-for`의 맨 앞 값.
4. RPC `count_project_view`가 `(project_id, viewer_hash)`당 1회만 집계. 원본 IP는 저장하지 않습니다. 비밀값을 섞는 이유는 IP 공간이 좁아 해시만으로는 전수 대입으로 되맞출 수 있기 때문입니다.

**응원 수는 집계 뷰로:** 누가 응원했는지(`liker_key`)를 가리려고 `project_likes` SELECT를 막자 `count(*)`까지 깨졌습니다(0036 → 0037). `(project_id, likes)`만 내보내는 `project_like_counts` 뷰(`security_invoker = false`)를 두고 화면이 이 뷰를 읽습니다.

---

## 4. 설계 판단 모음

| 판단 | 선택 | 근거 |
| :--- | :--- | :--- |
| 설정값을 못 읽으면? (제출) | **fail-open** — `canSubmitProject(open) = open ?? true` | 잠그면 대회 당일 아무도 제출 못 하는 사고(수습 불가). 잠깐 더 열린 건 운영진이 닫으면 됨 |
| 비밀값이 없으면? (`/api/health`) | **fail-closed** — `CRON_SECRET` 없으면 401 | 열어두면 설정을 빠뜨린 순간 공개 엔드포인트가 됨. 닫혀서 생기는 피해는 작음 |
| 정책 안에서 설정 읽기 | `submit_open()` · `team_edit_open()`을 `security definer set search_path = public`으로 | `event_settings`는 지금 누구나 읽을 수 있지만(0002), 정책이 부르는 함수는 **호출자가 누구든 같은 값을 읽어야** 합니다. 나중에 이 테이블 읽기를 막으면 호출자 권한 함수는 행이 안 보여 null → `coalesce(…, true)` → 제출이 조용히 열린 것으로 판정됩니다. `search_path` 고정은 소유자 권한 함수가 다른 스키마의 같은 이름 객체를 집어 들지 않게 합니다 |
| 권한 회수 방식 | 테이블 권한 전부 회수 → 안전한 컬럼만 GRANT (0024) | 테이블 권한이 있으면 컬럼 revoke는 무시됨. 새 컬럼이 생겨도 기본으로 잠김 |
| 막은 뒤의 읽기 경로 | 집계 전용 뷰 (0037) | 막는 것과 필요한 만큼 여는 것을 한 세트로 설계 |
| 인증 경로의 트리거 | 프로필 생성 실패는 경고로, 로그인은 통과 (0047) | 트리거 에러가 가입 트랜잭션 전체를 롤백해 로그인이 막혔음. 프로필은 나중에 채울 수 있음 |
| 운영 스위치 개수 | phase 하나 + 제출/팀 수정 토글 | 당일 운영진이 잘못 누를 버튼 수를 줄임 |

---

## 5. 테스트 전략

조용히 틀리는 부분부터 골라 세 층으로 나눴습니다.

| 층 | 대상 | 방식 | 실행 |
| :--- | :--- | :--- | :--- |
| 단위 | `src/lib`의 순수 함수: 경로 판정(`authGate`), 점수 정리(`scoring`), 제출·수정 스위치(`submitWindow`), 해시(`viewerHash`), 투표권(`ballot`), `format`, `fetchAll` | `node --test` | `npm test` |
| SQL 뷰 | `rankings`, `mid_rankings` | 마이그레이션 파일에서 뷰 정의를 잘라 **PGlite**(인메모리 Postgres)에서 실행하고 손계산 기대값과 비교. mock으로는 SQL 자체를 검증할 수 없어서 고른 방식 | `npm test` |
| RLS · 권한 | 역할별 허용·거부 8건 (`supabase/tests/rls.test.sql`) | 로컬 Supabase에 마이그레이션 64개를 그대로 적용하고 **pgTAP**으로 검사. PGlite에는 `auth.uid()`·역할·auth 트리거가 없어 분리 | GitHub Actions `db-tests` (`supabase/**` push 시) |

**RLS 테스트 원칙**

- **막힘과 열림을 쌍으로.** "누가 응원했는지 조회 불가"(7번)와 "응원 수는 조회 가능"(8번)처럼 짝을 둬야, 0036처럼 너무 많이 막는 회귀도 잡힙니다. 제출도 거부 3건(마감 후 팀장, 팀원, 다른 팀 팀장)과 허용 1건(열림 + 팀장)을 함께 둡니다.
- **에러가 아니라 데이터로 확인.** RLS `using`에 걸린 UPDATE는 에러 없이 0행 처리되므로, 행 단위 테스트는 "값이 그대로인가"를 검사합니다. 컬럼 GRANT 위반은 `42501`을 던지므로 `throws_ok`로 검사합니다.
- **일부러 깨 보기.** `projects`의 RLS를 끄고 돌리면 행 단위 테스트 3건만 실패하고, GRANT로 막은 권한 상승·순위 조회 테스트는 그대로 통과합니다. 테스트가 실제로 잡는다는 것과 RLS와 GRANT가 독립적으로 동작한다는 것을 함께 확인했습니다.
- **빈 DB에서 마이그레이션 재생.** CI를 처음 돌렸을 때 0029가 최신 Supabase의 스토리지 테이블 직접 삭제 차단에 막혔습니다. 운영 DB에는 이미 적용된 마이그레이션이라, 삭제가 거부되면 건너뛰도록 수정했습니다.

화면 단위(E2E) 테스트는 아직 없습니다 (아래 6장).

---

## 6. 알려진 한계와 개선안

| 지금 상태 | 그때 그렇게 한 이유 | 다시 한다면 |
| :--- | :--- | :--- |
| 상호평가(`team_scores`) 쓰기는 서버 액션 검증 + service role. 제출과 달리 DB 정책이 없음 | 자기 팀 제외, 기권, 점수 잠금 등 조건이 많아 앱 코드로 빠르게 구현 | 검증을 security definer RPC 하나로 모으거나 insert 정책으로 옮겨 DB에서 강제 |
| 방문자 해시 비밀값으로 service role 키 재사용 (`viewerHash.ts`) | 환경 변수를 늘리지 않으려고 | 전용 비밀값 분리. 키를 교체하면 해시가 전부 바뀌어 중복 판정이 초기화되는 문제도 함께 해결 |
| 최종 점수·수상팀이 `finalScores.ts`, `awards.ts`에 코드로 고정 | 현장 코인 투표와 외부 시트 집계로 바뀌어 뷰로 재계산 불가 | 확정값을 DB 테이블에 넣고 결과 페이지가 DB를 읽게. 배포 없이 수정 가능 |
| rankings 뷰가 13개 마이그레이션에 걸쳐 재정의됨 | 운영 중 대회 규칙이 계속 바뀜 | 규칙을 먼저 문서로 확정하고, 가중치·라운드를 설정값으로 빼 뷰 재작성을 줄이기 |
| 팀장 자동 연결이 이메일 문자열 일치에 기댐 | 로그인 수단이 메일함 소유를 증명하는 두 가지뿐이라 성립 | 로그인 수단을 늘릴 때 `email_confirmed_at` 확인 추가 |
| E2E 테스트 없음 | 1인 개발, 기간 제약 | 제출 · 평가 · 결과 공개 핵심 흐름만 Playwright로 |
