# 맥북 Claude Code 인계 · Infinity Notch

> **과거 Windows 인계 기록입니다.** 현재 Mac의 로컬 작업을 이어받을 때는 [최신 Claude Code 인계 프롬프트](CLAUDE-HANDOFF.md)를 사용하세요. 아래 복제·브랜치·연결 절차는 당시의 기록입니다.

아래 요청 전체를 맥북 Claude Code에 붙여넣으세요. 이미 앱 버튼을 연결했다면 이번 수정으로 스크립트 해시가 바뀌었으므로 테스트 프로젝트에서 다시 연결해야 합니다.

```text
Infinity Notch의 맥북 실기 검증과 후속 개발을 맡아줘. Windows에서 수정한 세 가지 문제부터 재현하고, 실패하면 원인을 찾아 최소 범위로 고친 다음 관련 검사와 전체 검사를 다시 실행해.

1. 기존 Claude 작업과 main을 보존해.
   원격은 https://github.com/madferit94/infinity-notch.git 이고 대상은 feature/context-snap-handoff야. HANDOFF-2026-12-30.md 1절처럼 별도 폴더에 새로 복제하거나 worktree를 만들어 원격 최신 커밋에서 mac/context-verification을 따. 같은 이름의 폴더나 브랜치가 있으면 미커밋 변경과 원격 차이를 확인하고 보존해. 강제 초기화, 덮어쓰기, 강제 푸시는 하지 마. origin, 현재 브랜치, 최신 SHA와 시작 커밋을 기록하고 아래 명령으로 세 수정이 포함됐는지 확인해.
   git merge-base --is-ancestor 618b2a7d447ef9399ebd9f23574288632a30d83e HEAD
   이 커밋은 수정 코드의 기준이야. 문서가 포함된 원격 최신 커밋에서 계속 작업해. HANDOFF-2026-12-30.md의 독립 재검수 기록, HERMES-PASEO.md, README.ko.md를 먼저 읽어.

2. Mac에서 먼저 빌드하고 검사해.
   macOS·Swift·Node·Python·에이전트 버전을 기록해. 화면 잠금을 풀고 저장소 최상단에서 아래를 실행해.
   scripts/check-all.sh
   node scripts/paseo-meter.test.mjs
   node scripts/paseo-handoff.test.mjs
   node scripts/check-handoff-race.mjs
   python3 -I -B scripts/check-hermes-coordinator.py
   Windows에서는 Swift 타입 검사와 macOS 앱 실행을 못 했어. Swift Testing에서 receiptRecognizesExistingDecisionPairsInBothOrders, slowReceiptOnlyAdvancesTheSameSelection, manualHermesButtonRechecksScopeAndUsesOnlyOneReceipt, manualHandoffProcessRoundTripsPrivateInputWithoutAShell를 확인해. check-brain-home.py가 만든 테스트 폴더의 home.log에서 manualHandoffGate=true와 lateReceiptInOpenSheet=true를 확인해. 화면 잠금 등으로 생략한 검사는 미실행으로 기록해. 실사용 클립보드 대신 스크립트의 전용 테스트 보드를 써.

3. 유료 모델 호출 없이 먼저 검증해.
   HERMES-PASEO.md 1절의 SDK를 설치한 뒤 python3 scripts/check-terminal.py를 다시 실행해 실제 Swift 수신기와 권한 철회를 확인해. check-handoff-sdk.mjs, check-codex-handoff.mjs, check-hermes-handoff.py 기본, --late, --slow-ack를 실행해. 파일 승인이 필요한 환경에서는 --expect-approval과 --late --slow-ack --expect-approval도 검사해. 설치한 Hermes Python과 실제 경로를 사용해. 실사용 데몬·기본 프로필·계정·승인 설정을 바꾸지 마. Windows에서는 실제 Hermes 도구, 비밀번호가 있는 임시 로컬 Paseo, Codex CLI를 사용했어. Swift 응답과 모델 답변은 모의 데이터였어. 격리 검사에서 Codex 버전별 prompt_cache_key와 세션 ID 형식 차이가 날 수 있어.

4. 아래 세 가지가 합격 기준이야.
   ① 늦은 인수. 노치에서 시작한 창과 세컨드 브레인 할 일 상세에서 시작한 창을 각각 확인해. 첫 조회가 read나 created로 끝나도 창을 닫거나 재전송하지 않고 같은 Notch 제목이 인수 확인으로 바뀌어야 해. 다른 선택·스냅·프로젝트·권한 변경 뒤에 낡은 상태가 섞이면 안 돼. 인수 후나 창을 닫은 뒤 해당 창의 조회가 멈춰야 해. 승인 표시는 조회 당시 상태야.
   ② 인증. 보호된 로컬 Paseo에서 첫 models, --probe, 실제 관찰까지 확인해. 가이드 2절과 일지 6절의 숨김 입력을 사용자가 직접 하게 해. INOTCH_PASEO_PASSWORD는 해당 프로세스에만 전달해. 누락하면 이유가 안내돼야 해. 비밀번호를 채팅·인자·설정·로그에 남기거나 기존 인증을 끄지 마. 앱에서는 사용자가 보안 입력란에 넣게 해.
   ③ 결정 순서. 격리 검사에서 storage와 ui를 양방향으로 선택해. 예전 역순 기록도 같은 선택이고 세션은 한 개여야 해. 결정 교체·제거 또는 다른 스냅은 불일치여야 해. 이 검사를 위해 실제 모델을 두 번 실행하지 마.

5. Quick Snap을 그대로 유지해.
   개발 번들을 빌드하고 python3 scripts/context-lab.py --start로 새 프로젝트와 전용 Support·Brain을 만들어. 출력된 enter.sh는 새 터미널에서 적용해. 실사용 앱·위키·전역 설정과 기존 Claude 상태 줄은 보존해. Claude Code 한 세션의 실제 컨텍스트 값과 노치가 맞는지, 새 요청·압축·만료·권한 철회 때 값이 사라지는지 확인해. Unknown·89%·90%와 응답 종료 후 대기는 MOCK으로 검사해. 토큰을 일부러 소모하지 마.
   HERMES-PASEO.md 2절의 사용자 표식 두 줄을 테스트 프로젝트에서 받아. Quick Snap으로 위키 저장과 기존 여섯 스톤·건틀렛·효과음을 확인해. 스냅, 자동 저장, 요청 복사, 연결, 창 열기, 취소 시 새 Codex 세션 수가 늘면 안 돼. 너는 HANDOFF-OK.md를 만들지 마.

6. 사용자 확인이 있을 때만 실제 한 건을 인계해.
   테스트 프로젝트에서만 브레인 읽기와 인계 권한을 켜. 모델을 조회하고 2절 A의 scripts/hermes_handoff.py로 meter와 storage를 미리 봐. 스크립트 해시가 바뀌었으므로 이전에 연결했어도 새 작업 폴더에서 같은 Support·Brain과 프로젝트를 사용해 --connect-app을 한 번 실행해. 기존 인계 기록은 지우지 마.
   노치 → Codex 인계 → 취소를 확인해. 세컨드 브레인 → meter → storage → 새 Codex에 인계…에서 같은 프로젝트·작업·결정·모델인지 확인해. 최신 스냅이 바뀌거나 권한이 철회되면 전송이 차단돼야 해.
   사용자에게 선택 내용과 예상 동작, 실제 모델 사용량이 발생할 수 있음을 알려 줘. 사용자가 직접 ‘Hermes로 인계’를 누를 때만 한 번 진행해. 버튼을 대신 누르거나 --dispatch 또는 채팅으로 실행하지 마. 사용자가 원하지 않으면 실모델 검사만 미실행으로 남겨. 생성 여부가 불명확해도 다시 보내지 마.
   Hermes의 brain_brief → brain_prepare_handoff → selection만 paseo_dispatch_codex에 전달 → 새 Codex 한 개 → notch_receive_handoff → 근거를 포함한 notch_acknowledge_handoff → paseo_codex_status를 대조해. acknowledged는 인수 확인이야. approval_required면 사용자가 Paseo에서 요청을 검토하도록 알려 줘. 자동 승인하지 마. idle만으로 완료라고 판단하지 마. HANDOFF-OK.md가 OK 한 줄인지, 그 외 변경이 없는지 확인해. 완료 표식은 사용자가 결과를 확인한 후 남기게 해. 예전 스냅·이미 완료된 일·MOCK·에이전트 제안은 인계가 차단돼야 해.

7. 실제 감지는 세션마다 따로 확인해.
   일지 6절대로 지정한 테스트 에이전트만 진단해. Paseo의 Claude Code·Codex·Antigravity 각각에 대해 세션 감지, 사용량 수신, 노치 표시, 스냅 가능 여부를 따로 기록해. 값이 없거나 대상이 불확실하면 Unknown을 유지해. Hermes는 총괄로만 써. 검사가 끝나면 테스트 프로젝트의 인계 및 읽기 권한을 끄고 테스트 세션만 정리해.

8. 결과를 남겨 줘.
   preview/second-brain-concept.png는 시안이야. 세컨드 브레인은 기록을 보여 주고 온톨로지는 관계를 표현해. LocalDecisionProvider는 문장 규칙을 사용해. 로컬 LLM 연동은 시안과 실제 구현을 구분해.
   실패부터 수정하고 회귀 검사를 추가해. HANDOFF-2026-12-30.md 아래에 날짜, 시작 커밋, 통과·실패·미실행, 제공자별 결과, 변경 사항과 다음 한 단계를 기록해. 개인 경로·원문·세션 ID·인증 정보는 남기지 마. 변경은 mac/context-verification에만 커밋해. main과 feature/context-snap-handoff에는 푸시하거나 병합하지 마. 브랜치와 커밋, 실제 앱에서 확인한 동작을 한국어로 보고해.
```
