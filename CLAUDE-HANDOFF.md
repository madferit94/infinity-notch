Infinity Notch의 Mac 개발을 인수해 주세요. 이번 역할은 Codex가 수정한 로컬 버전의 독립 검수와 후속 개발입니다. 모든 보고와 작업일지는 한국어로 작성해 주세요. 계획에서 멈추지 말고 재현, 수정, 재검증까지 진행하세요.

## 1. 이 Mac의 로컬 작업부터 보존하세요

- 작업 폴더는 `$HOME/workspace/infinity-notch-context`, 브랜치는 `mac/context-verification`입니다. `위키프로젝트` 폴더와 설치 앱은 그대로 두세요.
- 해당 폴더로 이동해 `pwd`, `git status --short --branch`, `git rev-parse HEAD`, `git log --oneline -10`, `git diff --stat`, `git diff --cached --stat`을 확인하세요. 기존 작업과 미추적 파일을 보존하세요.
- 이번 인계의 마지막 앱 변경은 `70ae2d8`, 화면 검사는 `43f7d1b`, 마지막 검사 도구는 `52845d4`입니다. 이후 문서 커밋이 있습니다. `git merge-base --is-ancestor 52845d4 HEAD`로 포함 여부를 확인하세요. 원격 Mac 기준은 당시 `fbdd9b6`이어서 새로 복제하면 최신 수정이 빠집니다. 경로·브랜치·이력이 다르면 임의로 전환하거나 덮어쓰지 말고 차이부터 보고하세요.
- `STATE.md` → `WORKLOG.md` 마지막 항목 → `HANDOFF-2026-12-30.md` 마지막 자체 검수와 Mac 실사용 기록 → `HANDOFF-QA-2026-12-30.md` 순으로 읽으세요. `MAC-CLAUDE.md`는 Windows 시점의 과거 지시입니다. 과거의 브랜치·복제·연결 절차를 다시 실행하지 마세요. 필요하면 `HERMES-PASEO.md`, `README.ko.md`, `Package.swift`를 참고하고 코드와 실제 결과를 우선하세요.

## 2. 우선순위와 합격 기준

목표는 여러 에이전트가 같은 프로젝트의 근거를 공유하면서 다른 프로젝트의 자료는 서로 섞이지 않는 것입니다. Quick Snap은 저장만 합니다. 인수 확인과 실제 작업 완료도 분리하세요.

1. `git diff --stat 3c11bc3..HEAD`로 전체 범위를 확인하세요. 본문 재공개 차단은 `2b7b964`, 대기 응답에서 타 프로젝트 경로를 숨긴 수정은 `70ae2d8`입니다. `PublicationScope.swift`, `Snap.swift`, `Conflicts.swift`, `Erasure.swift`, `Engine.swift`를 대조하세요. 저장 직후 앱이 중단되고 그 사이 세션 권한이 철회되면 구버전이 이전 본문을 다시 공개했습니다. `PublicationRecoveryTests.swift`와 `scripts/check-upgrade.py`의 기존 사례를 확인하고 별도 실패 조건을 하나 이상 설계하세요.
2. **첫 개발 과제는 프로젝트 간 저장 대기 해소입니다.** A의 위키 공개가 권한 철회로 보류되면 공용 색인·로그 때문에 B도 저장·삭제가 대기합니다. `aDifferentProjectWaitsWithoutLearningTheRevokedProjectPath` 두 조건을 먼저 실행하세요. 이어서 A의 권한을 다시 켜지 않아도 B의 저장을 안전하게 마칠 수 있게 개선하세요. 공용 파일의 이전 내용·외부 편집을 보존하고, A의 새 본문·경로는 B에 표시하지 마세요. A의 보류 상태를 삭제하거나 검증을 건너뛰지 마세요. 복구 시 공용 색인에서 B가 사라지면 실패입니다. 대기 대신 독립 저장이 가능해지면 기존 검사도 새 안전 조건에 맞춰 강화하세요.
3. 여러 파일 중 일부만 교체된 시점과 스풀(수집 직후의 임시 대기 파일)에만 원문이 남은 시점에 본문 수집을 끄세요. `scripts/check-upgrade.py`에서 전환 전에 수집된 대기 본문 1건이 전환 후 로컬 원장으로 이동했고 위키·인계 문서·검색·MCP에서는 보이지 않았습니다. 이 보존 동작을 사용자에게 정확히 알리세요. 재시작, 터미널 재시도, 외부 편집 충돌 처리와 권한 복원 순서를 바꿔 보세요. 새 위키·인계·검색 색인과 MCP 응답, 이전 세대의 해시, 원장 저장 위치와 중복 건수를 함께 대조하세요. 이미 공개된 사용자 파일은 자동 삭제하거나 덮어쓰지 마세요. 권한 복원 시 원래 세대가 한 번만 복구되는지도 확인하세요.
4. 소규모 저장은 `scripts/check-history-scale.sh --series`로 재현하세요. 300회 중 마지막 50회의 저장 지연이 처음 50회보다 길었습니다. 문서 크기와 저장 횟수 중 어느 쪽이 영향을 미치는지 분리해 측정하세요. 입력 대기 중 제공값 유지, 압축 이후 오래된 사용량, 실제값과 추정치 분리도 회귀 검사하세요. 불확실한 결정과 에이전트 제안은 사용자 확정으로 승격하지 마세요.

## 3. 이전 검증의 경계

- 앞선 Claude Code의 격리 실기에서 직접 실행한 Claude와 Paseo를 거친 Claude는 작업 저장을 확인했습니다. Paseo의 Codex는 목록과 사용량을 확인했지만 신뢰 전 훅의 작업 저장은 0건이었습니다. Antigravity는 당시 공급자 오류로 미실행입니다. 최신 코드에서는 합성 입력으로 검사했으므로 실연동으로 보고하지 마세요.
- 직전 격리 검사에서 Swift 180개, 종합 23개가 통과했습니다. 재현 기록은 `HANDOFF-2026-12-30.md` 끝부분, 전후 화면은 로컬 `build/qa-2153-ui/captures/index.html`에 있습니다.
- `endedSessionKeepsItsLastValueOnlyForTheSaveItsEndingScheduled`, `meterSessionIsolationExpirationAndReset`, `aTaskAnAgentWroteSaysSoUntilThePersonWritesIt`도 다시 확인하세요. 이전 결과를 통과 수에 합산하지 마세요.

## 4. 검증과 종료 기준

- 모든 실행은 지정 프로젝트의 새 `build/` 하위 격리 폴더에서 진행하세요. 기존 시험장을 재사용하지 마세요. `INOTCH_SUPPORT`, `INOTCH_BRAIN`을 둘 다 명시하고 임시 파일과 시험용 휴지통도 그 안에 두세요. 각 스크립트의 쓰기 범위와 대상 번들을 먼저 확인하세요.
- 새 격리 복사본에 현재 `Package.swift`, `Sources/`, `Tests/`, `scripts/`, `assets/`를 반영하고 차이가 없는지 확인하세요. 필요하면 이 프로젝트에 이미 있는 시험용 SDK와 이전 개발 번들의 복사본만 사용하세요. 이번에 사용한 개발용 사본은 원래 작업 폴더 기준 `build/qa-2153-ui/build/legacy/InfinityNotch.app`입니다. 새 시험장의 `build/legacy/`로 복사해 사용하세요. 필요한 Paseo 시험용 SDK가 있다면 같은 위치의 `build/paseo-handoff/` 사본만 쓰세요. 개인용 설치 앱은 시험에 사용하지 마세요.
- 증분마다 관련 검사를 실행하세요. 최종적으로 `scripts/build.sh`, `scripts/test.sh`, `scripts/bundle-app.sh`, `scripts/check-all.sh`를 실행하세요. 추가 검사는 `python3 scripts/check-upgrade.py --previous build/legacy/InfinityNotch.app`, `node scripts/paseo-meter.test.mjs`, `scripts/check-history-scale.sh`, `scripts/check-history-scale.sh --series`입니다. 검사 자료가 없거나 화면이 잠겨 있으면 미실행으로 기록하고 가능한 검사를 계속하세요.
- 화면 검사는 한 번에 하나씩 진행하세요. 그래프, 파일 관계, 브레인 홈, 스냅 표시를 확인하고 `manualHandoffGate`, `lateReceiptInOpenSheet`, `waitingProjectPrivacy`가 실제로 통과했는지 기록하세요. 합성 입력(MOCK), 실제 앱 실행, 공급자 실연동, 작업 결과물 검증을 구분하세요. `acknowledged`는 인수 확인이고 `idle`은 대기입니다.
- 실제 사용자 세션·대화나 인증정보에 접근하지 마세요. 실제 훅·전역 설정 변경, 소프트웨어 설치, 유료 API, 실제 압축·초기화, 다른 에이전트 생성·중단, Hermes 연결·발송, Paseo 승인 대행, 설치 앱 교체, 외부 전송, 푸시·병합은 하지 마세요. 실제 인계 버튼과 `--dispatch`를 실행하거나 인계 결과 파일을 대신 만들지 마세요. 강제 초기화와 강제 푸시는 금지합니다.
- 확인한 문제별로 심각도, 재현 조건, 원인, 수정 파일, 변경 전후 결과를 남기세요. 검증한 본인 변경분만 기능별 로컬 커밋으로 보존하고 `WORKLOG.md`, `STATE.md`와 기존 인계 문서를 KST 기준으로 갱신하세요. 개인 경로·세션 ID·대화 원문·키는 기록하지 마세요. 마지막에는 통과·실패·미실행 수, 남은 위험, 다음 작업과 승인 필요 항목을 알려 주세요.
