# Hermes가 Paseo에서 새 Codex에 작업 한 건을 맡기기

**한 번 연결한 뒤에는 Hermes에게 작업 키만 말하면 된다.** 예를 들어 “`meter`를 `storage` 결정과 함께 새 Codex에 인계하고 인수 여부와 승인 대기를 알려 줘”라고 요청한다. 세컨드 브레인에서 선택한 키를 확실히 지정하려면 **Hermes 자동 인계 요청 복사**를 쓴다.

| 순서 | 실제로 일어나는 일 |
|---|---|
| 1. 저장 | 사용자가 작성한 할 일과 결정이 Quick Snap으로 검증된 스냅에 들어간다. |
| 2. 총괄 | Hermes가 `brain_brief`와 `brain_prepare_handoff`로 작업 한 건과 현재 결정 최대 두 개를 확인한다. |
| 3. 실행 | Hermes가 반환된 `selection`만 `paseo_dispatch_codex`에 보낸다. [Paseo SDK](https://paseo.sh/docs/reference/sdk)가 같은 프로젝트에 보이는 Codex 세션 하나를 만들면서 첫 안내문도 보낸다. |
| 4. 인수 | 새 Codex가 `notch_receive_handoff`로 선택된 표식만 받아 근거를 대조하고 `notch_acknowledge_handoff`로 인수를 확인한다. 이후 해당 작업을 진행한다. |
| 5. 확인 | 세컨드 브레인과 Hermes에서 인수 상태를 본다. Hermes는 진행 중인 Codex의 승인 대기도 조회할 수 있다. 결과와 변경 파일은 따로 확인한다. |

기본값은 꺼짐이다. 스냅, 90% 자동 저장, 앱의 복사 버튼만으로는 모델 세션이 열리지 않는다. **프로젝트 권한을 켜고 총괄에 도구를 연결하면 Hermes가 호출할 때마다 새 사용자 작업에 모델 비용이 발생할 수 있다.** 작업마다 앱에서 확인창을 다시 띄우지는 않는다. Hermes에 인계를 요청한 경우에만 도구를 쓰도록 설정한다.

## 1. 모델 호출 없이 연결 검사

[맥북 인계 일지](HANDOFF-2026-12-30.md)의 분리된 작업 폴더에서 시작한다. Node 22.16 이상과 npm, Codex CLI를 사용한다. 선택형 의존성은 이 복제본의 `build` 아래에만 설치한다. 아래 조합은 Paseo 0.23.2 기준이다. 이전 버전의 데몬은 기존 설치를 유지하고 해당 데몬과 호환되는 클라이언트를 사용한다.

```bash
node --version
codex --version
node scripts/paseo-handoff.test.mjs
mkdir -p build/paseo-handoff &&
npm install --prefix build/paseo-handoff --no-audit --no-fund --ignore-scripts @getpaseo/client@0.23.2 @modelcontextprotocol/sdk@1.32.3 &&
node scripts/check-handoff-sdk.mjs &&
node scripts/check-codex-handoff.mjs
```

첫 검사는 추가 패키지 없이 동작한다. 두 번째는 실제 SDK에 모의 데몬 응답을 보낸다. 세 번째는 임시 `CODEX_HOME`으로 실제 [Codex App Server](https://developers.openai.com/codex/app-server/)의 일회성 스레드를 만들고 두 도구만 직접 호출한다.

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

두 번 모두 마지막 `PASS`와 종료 코드 0을 확인한다. 두 번째 검사는 수신 도구를 일부러 첫 모델 요청보다 늦게 공개한다. 이 경우에 한해 `get_goal`로 새 스레드의 목표를 확인하고 같은 세션에서 한 번 더 도구를 찾는다. 이 검사에는 `get_goal`을 제공하는 Codex가 필요하다.

검사마다 빈 홈, 테스트 프로젝트, 무작위 비밀번호를 쓰는 로컬 Paseo 데몬과 로컬 응답 서버를 새로 만든다. 등록된 모델 목록을 확인한 시점에 세션이 0개, 같은 작업을 두 번 요청한 후에는 1개여야 한다. Hermes의 호출 순서, 스냅 데이터, 모델 응답은 정해진 예시다. 실제 MCP 클라이언트, Paseo의 Codex 어댑터와 Codex CLI가 통신한다. 개인 계정, 결제 모델, 기존 데몬을 사용하지 않는다. Mac 앱의 권한 검사와 모델이 스스로 작업을 수행하는지는 다음 절에서 확인한다.

파일 작업까지 시험하려면 환경에 맞는 **선택 검사 하나**를 고른다. 두 검사 모두 인수 뒤에만 임시 프로젝트에서 `HANDOFF-OK.md` 한 개를 새로 만들도록 요청한다. 기존 파일은 덮어쓰지 않고 승인 설정도 바꾸지 않는다.

- `--expect-approval`은 실행 승인 요청이 발생하는 환경에서 사용한다. Hermes가 `approval_required`를 보고하고 임시 프로젝트가 비어 있어야 통과한다.
- `--work`는 해당 동작이 이미 허용된 환경에서 사용한다. 새 파일 한 개의 내용이 `OK` 한 줄이어야 통과한다. 승인이 필요하면 검사에 실패하며 승인을 대신 보내지 않는다.
- 어느 쪽이든 `--late`를 함께 붙일 수 있다. 이 검사는 임시 폴더와 테스트 데몬을 종료할 때 정리한다.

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

4. 맥북의 로컬 Paseo에서 Codex를 사용할 수 있어야 한다. 기본 포트는 아래 예시의 `6767`이다. 실제 로컬 포트와 다르면 두 명령 모두 바꾼다. `models`는 Codex 모델 ID만 나열한다. 모델이 안 보이면 Paseo에서 Codex 연결을 먼저 점검한다.

```bash
cd "$PROJECT" &&
BRIDGE="$INOTCH_REPO/scripts/paseo-handoff.mjs" &&
node "$BRIDGE" models 6767
```

5. 출력된 모델 ID 하나를 사용한다. `setup`은 [Hermes MCP 설정](https://hermesagent.com/docs/user-guide/features/mcp)용 JSON을 **출력만** 한다. 기존 프로필과 분리한 테스트용 `config.yaml`의 `mcp_servers`에 두 항목을 한 번씩 넣는다. `infinity_notch`는 프로젝트 읽기용이고 `infinity_paseo`는 총괄만 쓴다. 기존 설정 전체를 덮어쓰거나 두 항목을 Codex 전역 설정에 복사하지 않는다.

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

프로젝트 루트에서 해당 프로필의 Hermes를 시작하거나 MCP 설정을 다시 읽힌다. 세컨드 브레인의 `meter`에서 `storage`를 선택해 **Hermes 자동 인계 요청 복사**를 누르고 Hermes에 붙여 넣는다. 또는 Hermes에 아래 요청을 한 번 보낸다. 도구 이름 앞에 `mcp__infinity_notch__`나 `mcp__infinity_paseo__`가 붙을 수 있다.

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

- 같은 사용자 표식으로 다시 요청하면 `duplicate: true`가 된다. 스냅이나 결정 선택이 바뀌었다면 `selection_matches: false`다. 이전 작업이 이미 진행 중인지 확인하고, 새로 맡길 필요가 있을 때만 사용자가 할 일 표식을 다시 작성해 스냅한다.
- 실제 모델 시험에서는 Paseo의 세션 한 개, 근거 인수, `HANDOFF-OK.md`의 내용 `OK`와 다른 변경이 없는지 각각 확인한다. `[완료 meter]`는 결과를 확인한 사용자가 직접 남기고 다시 스냅한다. 옛 요청은 거절돼야 한다.
- 저장과 자동 인계를 끄려면 먼저 인계 스위치를 끄고 필요에 따라 읽기 권한과 자동 저장도 끈다. 이미 시작한 모델은 Paseo에서 중지한다. 테스트 프로필만 종료하고 기존 앱과 프로젝트 설정은 보존한다.

## 4. 전달 범위와 실패 시 확인할 곳

Hermes는 프로젝트 읽기 도구로 선택한 근거를 조회할 수 있다. 첫 Codex 요청에는 고정 안내문과 수신 도구 연결 정보가 들어간다. 새 세션은 해당 도구에서 전체 채팅 대신 선택한 작업·결정·이유·근거 ID만 받는다. 모델에 전달한 내용은 모델 서비스에 전송될 수 있다. 이 연결이 추가하는 수신 도구는 두 개뿐이다. 사용자가 미리 등록한 Codex 도구와 프로젝트 파일에 대한 기존 권한은 별개다.

- `denied`, `project_mismatch`는 정확한 프로젝트 루트, 전용 Support·Brain, 읽기·자동 인계 스위치, 일시정지 여부를 본다.
- `mock_not_allowed`, `selection_unavailable`, `stale_snapshot`이면 새로 확인한다. 개발 예시, 에이전트 제안, 완료된 일, 과거 스냅은 실제 실행에 쓸 수 없다.
- `paseo_unavailable`, `codex_unavailable`이면 로컬 포트·인증·제공자 상태와 SDK 호환성을 확인한다. 임의의 원격 주소나 다른 모델로 바꾸지 않는다.
- 영수증은 `INOTCH_SUPPORT/paseo-handoffs-v1` 아래에 해시와 상태별 빈 폴더로만 남는다. 같은 프로젝트라도 서로 다른 Support·Brain을 쓴다면 중복 방지 기록을 공유하지 않는다. 진행 중인 영수증을 지우고 재시도하지 않는다.
