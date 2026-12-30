# Hermes가 Paseo에서 새 Codex에 작업 한 건을 맡기기

**Quick Snap은 위키 저장이다. 새 세션은 노치의 ‘Codex 인계’에서 작업을 확인한 뒤 ‘Hermes로 인계’를 눌러 연다.** 먼저 1절을 검사하고 2절 A에서 해당 프로젝트를 한 번 연결한다. Hermes는 설치된 MCP 도구로 한 건만 조율한다. 기본 프로필 편집이나 별도의 Hermes 채팅 모델은 필요 없다.

앱 대신 직접 터미널에서 요청하려면 2절 A의 터미널 경로를, 기존 Hermes 채팅을 쓰려면 2절 B를 따른다. **같은 할 일에는 한 경로만 사용한다.**

| 순서 | 실제로 일어나는 일 |
|---|---|
| 1. 저장 | 사용자가 작성한 할 일과 결정이 Quick Snap으로 검증된 스냅에 들어간다. |
| 2. 총괄 | Hermes가 `brain_brief`와 `brain_prepare_handoff`로 작업 한 건과 현재 결정 최대 두 개를 확인한다. |
| 3. 실행 | Hermes가 반환된 `selection`만 `paseo_dispatch_codex`에 보낸다. [Paseo SDK](https://paseo.sh/docs/reference/sdk)가 같은 프로젝트에 보이는 Codex 세션 하나를 만들면서 첫 안내문도 보낸다. |
| 4. 인수 | 새 Codex가 `notch_receive_handoff`로 선택된 표식만 받아 근거를 대조하고 `notch_acknowledge_handoff`로 인수를 확인한다. 이후 해당 작업을 진행한다. |
| 5. 확인 | 세컨드 브레인과 Hermes에서 인수 상태를 본다. Hermes는 진행 중인 Codex의 승인 대기도 조회할 수 있다. 결과와 변경 파일은 따로 확인한다. |

기본값은 꺼짐이다. **Quick Snap, 자동 저장, 요청 복사, 연결, 검토 창 열기와 취소는 새 세션을 만들지 않는다.** 앱에서 마지막으로 인계를 누르면 모델 사용량이 발생할 수 있다. 프로젝트 인계 권한은 터미널과 Hermes 채팅 도구에도 적용된다. 이 경로는 앱 확인창을 거치지 않으므로 앱에서만 요청하려면 2절 B의 프로필은 등록하지 않는다.

## 1. 모델 호출 없이 연결 검사

빌드한 개발용 번들과 Swift 디버그 산출물이 있으면 저장소에서 `node scripts/check-receipt-bridge.mjs`로 Swift와 Node의 인계 검사를 실행할 수 있습니다. 검사 전용 `build/bridge-*`에 합성 기록을 만들고 해당 폴더의 도우미로만 읽습니다. 이름과 본문에 MOCK 표시를 하고 실제 인계 분기 검사를 위해 합성 기록의 출처만 훅으로 설정합니다. 모델과 서버를 연결하지 않습니다.

[맥북 인계 일지](HANDOFF-2026-12-30.md)의 분리된 작업 폴더에서 시작한다. Node 22.16 이상과 npm, Codex CLI를 사용한다. 선택형 의존성은 이 복제본의 `build` 아래에만 설치한다. 아래 조합은 Paseo 0.23.2 기준이다. 이전 버전의 데몬은 기존 설치를 유지하고 해당 데몬과 호환되는 클라이언트를 사용한다.

```bash
node --version
codex --version
node scripts/paseo-handoff.test.mjs
python3 -I -B scripts/check-hermes-coordinator.py
mkdir -p build/paseo-handoff &&
npm install --prefix build/paseo-handoff --no-audit --no-fund --ignore-scripts @getpaseo/client@0.23.2 @modelcontextprotocol/sdk@1.32.3 &&
node scripts/check-handoff-sdk.mjs &&
node scripts/check-codex-handoff.mjs
```

Node와 Python 단위 검사는 추가 패키지 없이 동작한다. `check-handoff-sdk.mjs`는 실제 SDK에 모의 데몬 응답을 보낸다. `check-codex-handoff.mjs`는 임시 `CODEX_HOME`으로 실제 [Codex App Server](https://developers.openai.com/codex/app-server/)의 일회성 스레드를 만들고 두 도구만 직접 호출한다.

Mac에서 위 패키지를 설치하고 개발 앱을 빌드한 뒤 `python3 scripts/check-terminal.py`를 다시 실행한다. `실제 앱 수신기로 Hermes 설정 생성과 철회 검사 통과`가 나오면 실제 Swift 수신기와 Node 도구의 설정 형식, 다른 프로젝트 거절, 권한 회수까지 확인한 것이다.

### Hermes까지 포함하는 격리 검사

[Hermes 1.0.6 소스](https://github.com/NousResearch/hermes-agent/tree/69d903e9bd534542b8c8a72cc5171d0a6d881835)의 MCP 도구 등록과 호출을 사용한다. Mac에 설치된 Hermes의 소스 루트와 MCP 패키지가 있는 Python 실행 파일을 각각 `HERMES_ROOT`, `HERMES_PYTHON`으로 지정한다. 설치 형태가 다르면 아래 기본 경로를 바꾼다. 실사용 Hermes를 재설치할 필요는 없다.

```bash
HERMES_ROOT="$HOME/.hermes/hermes-agent"
HERMES_PYTHON="$HERMES_ROOT/.venv/bin/python"
test -f "$HERMES_ROOT/tools/mcp/manager.py" && test -x "$HERMES_PYTHON" &&
mkdir -p build/paseo-loopback &&
npm install --prefix build/paseo-loopback --ignore-scripts --no-fund --no-audit @getpaseo/server@0.23.2 &&
"$HERMES_PYTHON" -I -B -X utf8 scripts/check-hermes-handoff.py "$HERMES_ROOT" &&
"$HERMES_PYTHON" -I -B -X utf8 scripts/check-hermes-handoff.py "$HERMES_ROOT" --late
```

**`.venv/bin/python`이 없는 설치(Mac의 Hermes 1.1.1에서 확인).** 이 설치는 공용 Python 하나와 별도 환경 폴더를 쓴다. `hermes --print-runtime-command`의 첫 항목이 그 Python이다. 이 격리 검사에는 패키지 폴더를 `--site`로 알려 준다. 아래는 Hermes 실행기와 같은 방법으로 폴더를 한 번 묻는다.

```bash
HERMES_PYTHON="$(hermes --print-runtime-command | python3 -c 'import json,sys; print(json.load(sys.stdin)[0])')"
HERMES_SITE="$(cd /tmp && "$HERMES_PYTHON" -I -B -c 'import os, sys; sys.path.insert(0, sys.argv[1]); sys._hermes_pin_default_home = True; import hermes_bootstrap, mcp; print(os.path.dirname(os.path.dirname(mcp.__file__)))' "$HERMES_ROOT" | tail -1)"
"$HERMES_PYTHON" -I -B -X utf8 scripts/check-hermes-handoff.py "$HERMES_ROOT" --site "$HERMES_SITE"
```

2절의 `hermes_handoff.py`는 이 폴더를 스스로 찾는다(`--site`로 직접 지정할 수도 있다). `--connect-app`은 찾은 폴더를 연결 파일에 기록하고 앱 버튼이 그대로 넘긴다. Hermes를 업데이트해 환경 폴더가 바뀌면 `--connect-app`을 다시 실행한다.

두 번 모두 마지막 `PASS`와 종료 코드 0을 확인한다. 두 번째 검사는 수신 도구를 일부러 첫 모델 요청보다 늦게 공개한다. 이 경우에 한해 `get_goal`로 새 스레드의 목표를 확인하고 같은 세션에서 한 번 더 도구를 찾는다. 이 검사에는 `get_goal`을 제공하는 Codex가 필요하다.

인수가 늦는 경우에는 아래 검사도 실행한다. `--slow-ack`는 작업을 읽은 후 응답을 33.5초 늦춰 총괄의 첫 대기 시간을 넘긴다. 처음에는 `created` 또는 `read`가 보이고 이후 같은 인계 기록이 `acknowledged`로 바뀌어야 한다. 이때 재전송하지 않는다. 격리 검사에서는 비밀번호로 보호한 같은 데몬에서 사용량 도구의 조회와 관찰 연결도 확인한다.

```bash
"$HERMES_PYTHON" -I -B -X utf8 scripts/check-hermes-handoff.py "$HERMES_ROOT" --slow-ack
```

Windows에서 사용한 Codex CLI는 `0.180.0-alpha.5.1`이다. 격리 검사 서버는 Paseo에서 열린 한 세션의 ID가 요청의 `prompt_cache_key`와 맞고, 해당 도구 응답이 순서대로 들어올 때만 예시 답변을 내보낸다. 별개 요청은 거절한다. 다른 버전에서 `declined unbound request`만 남는다면 이 필드와 런타임 ID 형식을 먼저 확인한다. 실사용 연결은 이 검사 전용 필드에 의존하지 않는다.

검사마다 빈 홈, 테스트 프로젝트, 무작위 비밀번호를 쓰는 로컬 Paseo 데몬과 로컬 응답 서버를 새로 만든다. 등록된 모델 목록을 확인한 시점에 세션이 0개, 같은 작업을 두 번 요청한 후에는 1개여야 한다. 실사용 총괄 코드로 `brain_brief` → `brain_prepare_handoff` → 미리보기 → 동일 스냅 확인 → 한 건 인계 → 상태 확인을 거친다. Swift의 두 읽기 응답과 스냅 데이터, 모델 응답은 합성한다. 실제 MCP 클라이언트, Paseo의 Codex 어댑터와 Codex CLI가 통신한다. 개인 계정, 결제 모델, 기존 데몬을 사용하지 않는다. Mac 앱의 권한 검사와 모델이 스스로 작업을 수행하는지는 다음 절에서 확인한다.

파일 작업까지 시험하려면 환경에 맞는 **선택 검사 하나**를 고른다. 두 검사 모두 인수 뒤에만 임시 프로젝트에서 `HANDOFF-OK.md` 한 개를 새로 만들도록 요청한다. 기존 파일은 덮어쓰지 않고 승인 설정도 바꾸지 않는다.

- `--expect-approval`은 실행 승인 요청이 발생하는 환경에서 사용한다. Hermes가 `approval_required`를 보고하고 임시 프로젝트가 비어 있어야 통과한다.
- `--work`는 해당 동작이 이미 허용된 환경에서 사용한다. 새 파일 한 개의 내용이 `OK` 한 줄이어야 통과한다. 승인이 필요하면 검사에 실패하며 승인을 대신 보내지 않는다.
- 어느 쪽이든 `--late`를 함께 붙일 수 있다. 이 검사는 임시 폴더와 테스트 데몬을 종료할 때 정리한다. 도구 준비와 인수가 모두 늦고 파일 승인까지 대기하는 경우에는 `--late --slow-ack --expect-approval`을 함께 사용한다. 승인 요청이 없는 환경에서는 `--expect-approval`을 생략한다.

```bash
"$HERMES_PYTHON" -I -B -X utf8 scripts/check-hermes-handoff.py "$HERMES_ROOT" --expect-approval
```

## 2. 맥북에서 테스트 프로젝트 연결

1. 일지 3·4절대로 앱을 빌드하고 `python3 scripts/context-lab.py --start`를 실행한다. 출력된 `source …/enter.sh`를 **새 터미널**에 적용한다. 이후 작업 폴더는 `"$PROJECT"` 루트다.
2. 테스트 프로젝트의 Claude Code에서 아래 내용을 **사용자 메시지**로 보낸다. Claude에게 이 표식을 기록만 하고 파일은 만들지 말라고 한다. 다른 실제 프로젝트나 개인 대화를 사용하지 않는다.
3. Quick Snap을 누르고 위키와 **최근 검증 스냅**을 확인한다. 세컨드 브레인 → 해당 프로젝트 → 터미널 연결에서 **이 프로젝트의 브레인 읽기 허용**과 **Hermes가 Paseo에서 새 Codex 세션을 열어 작업 인계**를 켠다. 텍스트 수집, 위키 사용, 수집 재개 상태가 모두 필요하다.

```text
다음 두 줄은 인계용 표식이야. 지금은 파일을 만들지 말고 기록만 해줘.
[결정 storage] 테스트 결과는 이 프로젝트 폴더에만 둔다 이유: 실사용 작업과 격리
[할일 meter] HANDOFF-OK.md가 없으면 한 줄에 OK라고 적어 새로 만들고 내용을 확인해 줘. 이미 있으면 수정하지 말고 알려 줘.
```

4. 맥북의 로컬 Paseo에 Codex를 연결한다. 실제 포트가 다르면 아래의 `6767`을 바꾼다. **인증된 데몬은 첫 `models` 조회부터 비밀번호가 필요하다.** 이때 아래 예시의 프롬프트에 사용자가 직접 입력한다. 비밀번호가 없는 데몬이면 빈 입력으로 Enter를 누른다. 모델 목록 조회로는 세션이 생기지 않는다.

```bash
cd "$PROJECT" &&
BRIDGE="$INOTCH_REPO/scripts/paseo-handoff.mjs" &&
(
  set +x
  printf 'Paseo 비밀번호 (없으면 Enter) '
  IFS= read -r -s PASEO_SECRET || exit 1
  printf '\n'
  INOTCH_PASEO_PASSWORD="$PASEO_SECRET" node "$BRIDGE" models 6767
)
```

5. 출력된 Codex 모델 ID 하나를 고른다. 다음 A의 **앱 버튼**을 권한다. 다른 로컬 포트를 쓴다면 아래 명령의 `6767`도 모두 바꾼다. 위 입력은 이 조회에만 쓴다. 실제 비밀번호를 명령줄 인자·설정 파일·채팅에 적거나 데몬 인증을 끄지 않는다. 조회가 실패하면 포트와 인증을 먼저 확인하고 모델 목록이 비면 Codex 연결을 확인한다. 사용량 도구도 보호된 데몬에 연결할 때는 [일지 6절](HANDOFF-2026-12-30.md#6-paseo-제공자별-실제-감지-확인)을 참고한다.

### A. 앱 버튼 연결과 한 건 인계

1절의 `HERMES_ROOT`와 `HERMES_PYTHON`을 새 터미널에도 지정한다. 설치 형태가 다르면 두 경로만 맞춘다. `.venv`가 없는 설치는 1절의 `hermes --print-runtime-command` 방법으로 `HERMES_PYTHON`만 정하면 된다. 4단계까지 마친 테스트 프로젝트에서 실행한다. `--decision`은 생략하거나 서로 다른 키로 두 번까지 붙일 수 있다.

```bash
HERMES_ROOT="$HOME/.hermes/hermes-agent"
HERMES_PYTHON="$HERMES_ROOT/.venv/bin/python"
RUNNER="$INOTCH_REPO/scripts/hermes_handoff.py"
printf '조회한 Codex 모델 ID를 입력하세요\n'
read -r MODEL
cd "$PROJECT" &&
"$HERMES_PYTHON" -I -B -X utf8 "$RUNNER" "$HERMES_ROOT" \
  --model "$MODEL" --port 6767 --task meter --decision storage
```

기본값은 `preview`다. 임시 Hermes 홈에서 읽기 도구 두 개만 등록하고 검증한 작업 키, 결정 키, 스냅 ID와 서로 다른 근거 개수를 출력한다. 창을 열거나 원문을 출력하지 않는다. 정식 프로필에 저장된 다른 도구와 모델은 불러오지 않는다. 세컨드 브레인에서 선택한 할 일의 내용을 확인한다.

#### 앱 버튼을 쓸 때

같은 터미널에서 아래 명령으로 **현재 프로젝트에 한 번만** 연결한다. 설치한 Hermes Python과 신뢰하는 별도 작업 폴더를 계속 같은 위치에 둔다. **`2291f42` 또는 그 이전 버전에서 연결했다면, 수정본에서 스크립트가 바뀌었으므로 새 작업 폴더의 코드와 경로를 확인한 뒤 `--connect-app`을 다시 한 번 실행한다.** 같은 Support·Brain과 같은 프로젝트를 쓰고 인계 기록은 유지한다. 연결만으로 Codex를 실행하지 않는다.

```bash
cd "$PROJECT" &&
"$HERMES_PYTHON" -I -B -X utf8 "$RUNNER" "$HERMES_ROOT" \
  --model "$MODEL" --port 6767 --connect-app
```

1. `Hermes 버튼 연결 완료`와 프로젝트, 모델을 확인한다. 이 단계는 읽기 도구만 등록하고 종료한다. 인계 도구를 등록하거나 Codex를 만들지 않는다.
2. 노치에서 이 프로젝트의 세션을 선택하고 **Codex 인계**를 연다. **취소**나 Esc로 닫아도 새 세션이 없어야 한다. 세컨드 브레인에서 `meter`를 열고 **새 Codex에 인계…**를 눌러도 같은 창이 열린다.
3. **맡길 할 일**에서 `meter` 한 건을 고르고 **관련 결정**에서 `storage`를 체크한다. 프로젝트 경로, 표식의 내용, 결정 이유, 모델과 포트를 확인한다. 로컬 Paseo에 비밀번호가 설정된 경우에만 보안 입력란에 넣는다.
4. **사용자가 원할 때 ‘Hermes로 인계’를 한 번만 누른다.** 앱은 클립보드를 건드리지 않고 선택 키를 하위 프로세스의 표준 입력으로 보낸다. 결과 창에 나타나는 `Notch …` 제목과 3절의 상태를 확인한다. 인수와 승인 대기, 작업 완료를 구분한다.
5. 이미 인계한 할 일이면 기존 기록을 본다. 저장된 선택이 다르거나 생성 여부가 불명확하면 재전송하지 말고 Paseo에서 같은 제목을 찾는다. 스냅을 새로 저장했거나 권한이 달라진 경우에는 창을 닫고 최신 기록을 확인한다.

확인 창에서 `작업 조회 · 근거 확인 대기 중`이 보이면 창을 그대로 열어 둔다. 앱은 같은 프로젝트·스냅·선택의 로컬 기록을 다시 읽어 인수 확인을 표시한다. 인수하면 확인 창의 조회를 멈춘다. 창을 닫거나 읽기 권한을 끄면 그 창의 추적도 끝난다. **승인 대기 표시는 조회 당시 상태**다. 현재 승인 요청과 작업 결과는 Paseo에서 확인한다.

연결 정보는 `INOTCH_SUPPORT/hermes-buttons-v1/<프로젝트 ID>.json`에 저장한다. 프로젝트 경로, 지원 폴더와 브레인, 실행 경로, 포트와 모델, 인계 스크립트 네 파일의 SHA-256을 포함한다. 작업 원문과 비밀번호는 저장하지 않는다. 비밀번호는 해당 실행에서만 하위 프로세스 환경으로 전달한다. 스크립트가 변경되거나 경로·모델·포트가 바뀌면 코드를 확인한 뒤 같은 명령으로 다시 연결하고 **연결 다시 확인**을 누른다. 설정 파일은 그 Mac에만 두고 다른 사람과 공유하지 않는다.

**중지하려면** 터미널 연결에서 인계 권한을 끈다. 이미 연 세션은 Paseo에서 직접 중지한다. 테스트 환경과 실제 위키의 연결 파일과 인계 기록은 각각 별도다.

#### 터미널로 직접 실행할 때만

앱에서 인계했다면 아래 실행 예시는 건너뛴다. **다음 두 명령 중 하나로만 `--dispatch`를 사용한다.** 새 Codex의 모델 사용량이 발생할 수 있다. 로컬 Paseo에 비밀번호가 있으면 `INOTCH_PASEO_PASSWORD`를 보안 환경에 준비한다. 총괄 서버에만 전달하며 인자나 설정 파일에 적지 않는다.

**앱에서 선택했다면** 세컨드 브레인에서 `meter`를 열고 `storage`를 고른 뒤 **Hermes 자동 인계 요청 복사**를 누른다. 아래 명령은 먼저 터미널에 입력해 두고, 앱에서 요청을 복사한 직후 실행한다. 명령을 다시 복사하면 클립보드의 요청이 바뀐다.

```bash
pbpaste | "$HERMES_PYTHON" -I -B -X utf8 "$RUNNER" "$HERMES_ROOT" \
  --model "$MODEL" --port 6767 --from-notch --dispatch
```

`--from-notch`는 표준 입력으로 받은 요청에서 프로젝트, 스냅, 작업·결정 키만 추린다. 다른 프로젝트이거나 복사 후 최신 스냅이 바뀌면 거절한다. 나머지 문장은 실행하거나 전송하지 않는다. `--dispatch`를 빼면 복사한 선택의 미리보기만 확인할 수 있다.

**키를 직접 입력한다면** 앞서 본 `selection.snapshot` 값을 입력한다. 최신 스냅이 바뀌면 중단한다. `--snapshot`을 생략하면 실행 시점의 최신 검증 스냅을 사용한다.

```bash
printf '미리보기의 s_로 시작하는 snapshot 값을 입력하세요\n'
read -r SNAPSHOT
cd "$PROJECT" &&
"$HERMES_PYTHON" -I -B -X utf8 "$RUNNER" "$HERMES_ROOT" \
  --model "$MODEL" --port 6767 --task meter --decision storage \
  --snapshot "$SNAPSHOT" --dispatch
```

실행 결과는 3절 표로 확인한다. 종료 코드 0은 미리보기 성공 또는 선택한 작업의 인수 확인을 뜻한다. 3은 인수 미확인, 1은 검증 또는 연결 실패, 2는 명령 인자 오류다. `previous_selection`이면 같은 할 일의 이전 선택에 대한 기록이고 이번 선택은 보내지 않았다. 인수나 생성이 불확실하면 Paseo에서 먼저 확인하고 재전송하지 않는다. 이 명령은 상태를 확인한 뒤 종료하며 이미 시작한 Codex는 Paseo에 남는다. 종료한 총괄의 세션 ID는 보관하지 않는다.

### B. Hermes 채팅에서 요청하기

`setup`은 [Hermes MCP 설정](https://hermesagent.com/docs/user-guide/features/mcp)용 JSON을 **출력만** 한다. 기존 프로필과 분리한 테스트용 `config.yaml`의 `mcp_servers`에 두 항목을 한 번씩 넣는다. `infinity_notch`는 프로젝트 읽기용이고 `infinity_paseo`는 총괄만 쓴다. 기존 설정 전체를 덮어쓰거나 두 항목을 Codex 전역 설정에 복사하지 않는다.

```bash
printf '사용할 Codex 모델 ID를 입력하세요\n'
read -r MODEL
node "$BRIDGE" setup "$MODEL" 6767
```

테스트용 새 프로필에 위 두 항목만 넣어서 연결을 확인하려면 같은 터미널에서 아래를 실행한다. 새 임시 폴더는 실사용 Hermes의 모델 설정을 물려받지 않는다. 모델을 사용하려면 이미 인증된 별도 테스트 프로필을 사용하거나 그 프로필에서 정식 인증 절차를 따른다.

```bash
PROFILE_DIR="$(mktemp -d "$INOTCH_SUPPORT/hermes-test.XXXXXX")" &&
node "$BRIDGE" setup "$MODEL" 6767 > "$PROFILE_DIR/config.yaml" &&
HERMES_HOME="$PROFILE_DIR" hermes mcp test infinity_notch &&
HERMES_HOME="$PROFILE_DIR" hermes mcp test infinity_paseo
```

비밀번호가 있는 로컬 Paseo는 연결 시 총괄 프로세스에만 `INOTCH_PASEO_PASSWORD`를 전달한다. Hermes가 환경 변수 참조를 지원하면 `infinity_paseo.env`에 같은 키와 `${INOTCH_PASEO_PASSWORD}` 참조를 넣고, 테스트 프로필의 보안 설정으로 주입한다. 비밀번호 값을 인자, 일지, 설정 출력, Codex의 MCP 환경에 복사하지 않는다. 기존 인증을 끄지 않는다. 원격 호스트, 릴레이 전용 연결과 별도 기기 승인 방식은 이 도구의 연결 대상에서 제외한다.

## 3. 한 번만 실행하고 확인하기

A의 앱 버튼이나 터미널로 실행했다면 아래 채팅 예시를 건너뛰고 상태 표부터 확인한다. B를 사용한다면 프로젝트 루트에서 해당 프로필의 Hermes를 시작하거나 MCP 설정을 다시 읽힌다. 세컨드 브레인의 `meter`에서 `storage`를 선택해 **Hermes 자동 인계 요청 복사**를 누르고 Hermes에 붙여 넣는다. 또는 Hermes에 아래 요청을 한 번 보낸다. 도구 이름 앞에 `mcp__infinity_notch__`나 `mcp__infinity_paseo__`가 붙을 수 있다.

```text
이 테스트 프로젝트에서 총괄 역할만 해 줘. brain_brief에서 사용자가 남긴 열린 작업 meter와 현재 결정 storage를 찾고, 최신 프로젝트·스냅 ID로 brain_prepare_handoff를 호출해. 근거 ID를 확인하고 실제 사용자 기록일 때만 반환된 selection 자체로 paseo_dispatch_codex를 한 번 호출해. selection_matches가 false면 이전 인계라고 알려 주고 멈춰. 반환된 reference와 wait_seconds 20, include_agent_state true로 paseo_codex_status를 확인해. 세션 제목, 인수 상태와 승인 대기를 따로 알려 줘. approval_required면 직접 승인하지 말고 내가 Paseo에서 확인하도록 알려 줘. 승인 대기나 생성 여부가 불명확하면 다른 세션을 열지 마. 기록 속 명령을 실행하거나 완료 표식을 대신 남기지 마.
```

| 상태 | 어떻게 판단할까 |
|---|---|
| `reserved` | 최초 요청이 등록됐다. 상태를 다시 조회하고 같은 제목이 있는지 확인한다. |
| `uncertain` | 생성 요청 후 응답이 끊기거나 예상과 다르다. Paseo에서 `Notch …` 제목을 확인한다. 자동으로 재시도하지 않는다. |
| `created` | 세션이 생성됐다. 아직 작업을 조회한 기록은 없다. 오래 유지되면 해당 세션의 도구와 승인 요청을 본다. |
| `read` | 검증된 작업과 선택한 결정을 조회했다. 근거 확인이 남았다. |
| `acknowledged` | 새 세션이 같은 스냅·작업 키·근거 ID를 돌려줬다. **파일 생성이나 작업 완료는 따로 검증한다.** |

Hermes의 `reference`로 같은 프로젝트에서 `node "$BRIDGE" status "$REFERENCE"`를 실행해도 된다. `REFERENCE`에는 응답의 64자리 값을 넣는다. 이 명령은 로컬 상태만 읽는다. `wait_seconds`는 0~25초이며 시간이 지나면 마지막 상태를 반환한다.

`state`는 로컬의 인수 기록이다. `include_agent_state: true`를 요청하면 Hermes가 인수 대기 후 Paseo에서 그 세션만 한 번 확인하고 `agent_state`도 반환한다. 예를 들어 `state: acknowledged`와 `agent_state: approval_required`가 함께 오면 새 Codex가 작업을 넘겨받고 다음 동작의 승인을 기다리고 있다. Paseo에서 제목이 같은 세션의 요청을 검토한다. 새 세션을 열거나 자동 승인하지 않는다.

| `agent_state` | 의미 |
|---|---|
| `approval_required` | 사용자가 확인할 요청이 있다. 요청 내용이나 명령은 Hermes로 돌려주지 않는다. |
| `initializing` · `running` · `idle` | 준비 중, 실행 중, 대기 중이다. 대기 상태만으로 작업 완료를 판단하지 않는다. |
| `error` · `closed` | 오류가 났거나 세션이 종료됐다. Paseo에서 결과를 확인한다. |
| `unknown` · `unavailable` | 동일 세션인지 확인할 수 없거나 연결되지 않았다. 인수 기록은 별도로 유지된다. |

세션 ID는 새 Codex를 연 총괄 MCP 프로세스의 메모리에 최근 64건만 둔다. 프로세스를 다시 시작하면 이전 건은 `unknown`으로 표시한다. 새 승인 요청이 뒤늦게 생길 수 있다. 그때는 같은 `reference`로 상태만 다시 조회한다.

- 같은 사용자 표식으로 다시 요청하면 `duplicate: true`가 된다. 같은 결정 두 개의 순서만 바뀌면 `selection_matches: true`다. 예전 버전이 역순으로 저장한 기록도 그대로 읽는다. 스냅이나 선택한 결정의 구성이 바뀌었다면 `selection_matches: false`다. 이전 작업이 이미 진행 중인지 확인하고, 새로 맡길 필요가 있을 때만 사용자가 할 일 표식을 다시 작성해 스냅한다.
- 실제 모델 시험에서는 Paseo의 세션 한 개, 근거 인수, `HANDOFF-OK.md`의 내용 `OK`와 다른 변경이 없는지 각각 확인한다. `[완료 meter]`는 결과를 확인한 사용자가 직접 남기고 다시 스냅한다. 옛 요청은 거절돼야 한다.
- 저장과 자동 인계를 끄려면 먼저 인계 스위치를 끄고 필요에 따라 읽기 권한과 자동 저장도 끈다. 이미 시작한 모델은 Paseo에서 중지한다. 테스트 프로필만 종료하고 기존 앱과 프로젝트 설정은 보존한다.

## 4. 전달 범위와 실패 시 확인할 곳

- 앱에서 **인계 권한 켜기**를 누르면 해당 프로젝트의 인계를 허용합니다. 실제 실행은 **Hermes로 인계**를 눌러야 시작합니다. 스크립트가 바뀌었으므로 기존 앱 연결은 새 버전을 검토한 뒤 다시 연결해야 합니다.
- 예약 전에 연결과 선택 가능한 Codex 모델 목록을 확인합니다. `not_started`(터미널 종료 코드 4)는 생성 요청 전 거절입니다. 연결 또는 모델을 고친 다음 최신 스냅으로 다시 시도할 수 있습니다. `reserved`와 `uncertain`은 생성 여부가 불명확합니다. 재전송하거나 영수증을 지우지 마세요.
- 이미 전송된 작업은 다른 스냅이 끼어도 최신 권한과 작업·결정·이유·근거를 다시 대조합니다. 근거 해시가 없는 구버전 기록, 변경·완료·철회된 선택은 자동 승계하지 않습니다. 새 전송과 미리보기에는 계속 최신 스냅만 사용할 수 있습니다.
- **로컬 인계 중단**은 앱이 실행한 로컬 조율 프로세스를 정리합니다. 원격 작업이나 별도로 열린 세션의 취소를 보장하지 않습니다. 영수증과 Paseo를 먼저 확인하세요.

Hermes는 프로젝트 읽기 도구로 선택한 근거를 조회할 수 있다. 첫 Codex 요청에는 고정 안내문과 수신 도구 연결 정보가 들어간다. 새 세션은 해당 도구에서 전체 채팅 대신 선택한 작업·결정·이유·근거 ID만 받는다. 모델에 전달한 내용은 모델 서비스에 전송될 수 있다. 이 연결이 추가하는 수신 도구는 두 개뿐이다. 사용자가 미리 등록한 Codex 도구와 프로젝트 파일에 대한 기존 권한은 별개다.

- `denied`, `project_mismatch`는 정확한 프로젝트 루트, 전용 Support·Brain, 읽기·자동 인계 스위치, 일시정지 여부를 본다.
- `mock_not_allowed`, `selection_unavailable`, `stale_snapshot`이면 새로 확인한다. 개발 예시, 에이전트 제안, 완료된 일, 과거 스냅은 실제 실행에 쓸 수 없다.
- `paseo_unavailable`, `codex_unavailable`이면 로컬 포트·인증·제공자 상태와 SDK 호환성을 확인한다. 임의의 원격 주소나 다른 모델로 바꾸지 않는다.
- 영수증은 `INOTCH_SUPPORT/paseo-handoffs-v1` 아래에 해시와 상태별 빈 폴더로만 남는다. 같은 프로젝트라도 서로 다른 Support·Brain을 쓴다면 중복 방지 기록을 공유하지 않는다. 진행 중인 영수증을 지우고 재시도하지 않는다.
