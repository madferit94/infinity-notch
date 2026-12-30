# 맥북 Claude Code에 붙여넣을 요청

```text
Infinity Notch의 macOS 실기 검증과 후속 개발을 맡아줘. 계획만 제안하지 말고 실패를 재현하고 고친 다음, 테스트를 다시 실행해.

1. https://github.com/madferit94/infinity-notch.git 의 feature/context-snap-handoff가 Windows에서 만든 브랜치야. 기존 Claude 작업 폴더와 main을 보존해. 다른 폴더에 새로 clone하거나 별도 worktree를 만들고, 원격 최신 커밋에서 mac/context-verification 브랜치를 따. 같은 작업 폴더나 브랜치가 이미 있으면 미커밋 변경과 원격 차이를 먼저 확인하고 보존해. 강제 초기화·덮어쓰기·강제 푸시는 하지 마. origin, 현재 브랜치, 시작 커밋을 확인하고 작업해.

2. HANDOFF-2026-12-30.md, HERMES-PASEO.md, README.ko.md를 먼저 읽어. 원격 최신 버전에 Hermes 터미널 인계 커밋 ccf6ba7이 포함됐는지 확인해. macOS·Swift·Node·에이전트 버전을 기록하고 scripts/check-all.sh, node scripts/paseo-meter.test.mjs, node scripts/paseo-handoff.test.mjs, python3 -I -B scripts/check-hermes-coordinator.py를 실행해. Windows에서는 Swift 타입 검사와 앱 실행을 못 했어. 화면 잠금 등으로 건너뛴 검사는 따로 표시해. 실패하면 첫 원인부터 수정하고 관련 검사와 전체 검사를 다시 돌려.

3. HERMES-PASEO.md 1절에 따라 비용이 드는 모델 호출 없이 먼저 검사해. SDK 설치 후 python3 scripts/check-terminal.py를 한 번 더 돌려 실제 Swift 수신기의 설정 출력과 권한 철회를 확인해. check-handoff-sdk.mjs, check-codex-handoff.mjs와 실제 Hermes Python 환경을 이용한 check-hermes-handoff.py 기본 및 --late도 확인해. 설치 경로가 다르면 이 맥의 실제 경로를 찾아 사용해. 실사용 데몬·기본 프로필·계정을 바꾸지 마. 파일 작업 승인이 필요한 환경이면 --expect-approval로 프로젝트가 비어 있는지도 확인해. 승인 설정을 바꾸거나 자동 승인하지 마. Windows에서는 실제 Hermes 도구, 로컬 Paseo와 Codex CLI를 사용했지만 Swift 검증과 모델 응답은 합성 데이터였어. Codex 버전에 따라 격리 검사용 prompt_cache_key와 세션 ID 형식이 다를 수 있어. 실제 모델 테스트와 구분해.

4. 개발 번들을 빌드한 뒤 python3 scripts/context-lab.py --start로 새 테스트 프로젝트와 별도 Support·Brain을 준비해. 출력된 enter.sh는 새 터미널에서 적용해. 실사용 앱·위키·전역 설정·기존 Claude 상태 줄은 보존해. 먼저 Claude Code 한 세션의 컨텍스트 사용률이 노치의 같은 세션과 맞는지 확인해. 새 요청·압축·만료·권한 철회 시 값이 사라지는지 확인해. Unknown·89%·90% 경계와 응답 종료 후 대기는 MOCK으로 검사해. 테스트를 위해 실사용 토큰을 채우지 마. 기존 스톤·건틀렛·효과음은 그대로 유지해.

5. HERMES-PASEO.md 2절의 사용자 표식 두 줄을 테스트 프로젝트에서 받아 Quick Snap과 위키를 확인해. 너는 HANDOFF-OK.md를 만들지 마. 이 파일은 새 Codex의 실제 작업 여부를 판단하는 기준이야. 브레인 읽기와 인계 권한을 테스트 프로젝트에서만 켜고 models로 Codex 모델을 확인해. 2절 A의 scripts/hermes_handoff.py로 meter와 storage를 먼저 미리보기 해. 모델 세션이 생기지 않아야 해. Hermes는 총괄로만 써. 개인 설정이나 인증을 바꾸지 말고 필요한 사용자 입력이 있으면 해당 한 단계만 알려 줘.

6. 세컨드 브레인의 meter에서 storage를 선택해 ‘Hermes 자동 인계 요청 복사’를 눌러. 스냅이나 복사만으로 모델이 열리지 않아야 해. 직접 복사한 요청만 pbpaste로 --from-notch에 전달해 프로젝트·스냅·키가 일치하는지 확인해. 인계 전에는 미리보기만 실행해. 모델 사용량이 발생할 수 있으므로 2절 A의 --from-notch --dispatch로 한 건만 맡기고 2절 B의 채팅 경로로 중복 요청하지 마. 생성이 불명확하거나 인수 전이면 재전송하지 말고 같은 제목의 Paseo 세션을 확인해.

   Hermes의 brain_brief → brain_prepare_handoff → selection만 paseo_dispatch_codex에 전달 → 새 Codex 한 개 → notch_receive_handoff → 근거를 포함한 notch_acknowledge_handoff → paseo_codex_status 순서와 앱의 상태를 대조해. acknowledged는 인수 확인이야. agent_state가 approval_required면 세션 제목과 함께 사용자가 Paseo에서 검토하도록 알려 줘. 직접 승인하지 마. idle만으로 완료라고 판단하지 마. 실제 파일 내용이 OK 한 줄이고 다른 변경이 없는지 검사해. 권한 철회, 예전 스냅, 완료된 할 일, MOCK, 에이전트 제안은 실행을 막아야 해. 완료 표식은 사용자가 결과를 확인한 뒤 남기게 해. 끝나면 테스트용 자동 인계와 읽기 권한을 끄고 테스트 세션만 정리해.

7. 이 맥에서는 Paseo에 Claude Code, Codex, Antigravity를 연결해 써. 일지 6절의 node scripts/paseo-meter.mjs --probe로 지정한 테스트 에이전트만 진단해. 제공자별로 세션 감지, 실제 사용량 수신, 노치 표시, 스냅 가능 여부를 따로 확인해. 필드가 없거나 대상이 불확실하면 Unknown으로 유지해. 요금제나 누적 사용량으로 채우지 마.

8. 검증 결과를 기준으로 가장 큰 막힘부터 한 가지씩 수정하고 회귀 테스트를 추가해. 마지막에는 HANDOFF-2026-12-30.md 아래에 날짜, 시작 커밋, 통과·실패·미실행, 제공자별 결과, 수정 내역, 남은 문제와 다음 한 단계를 기록해. 개인 경로·원문·세션 ID·토큰·비밀키는 남기지 마. 변경은 mac/context-verification에만 커밋해. main과 feature/context-snap-handoff에는 푸시하거나 병합하지 마. 끝나면 현재 브랜치와 커밋, 실제 앱에서 확인한 동작을 한국어로 보고해.
```
