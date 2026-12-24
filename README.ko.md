# Infinity Notch

**macOS 노치에 머무는 코딩 에이전트용 기억 장치.**
노치에서 에이전트 세션을 지켜보고, 작업에서 얻은 지식을 로컬 Markdown 위키로 저장하고, 다음 에이전트에게 맥락을 넘겨줍니다.

[English README](README.md)

> **상태: 프로토타입.** 아래 기능은 실제 Mac에서 실행되고 테스트로 검증됩니다. 검증은 대부분 개발용 합성 이벤트(화면에 `MOCK`으로
> 표시)로 했습니다. 실제 세션은 지금까지 Mac 한 대에서 시험했습니다. Claude Code의 요청·Bash 명령·턴 종료·세션 종료를 받아
> Quick Snap으로 저장했고, Codex는 세션 시작만 받았습니다. 다른 에이전트가 인계를 이어받는 것은 아직 시험하지 않았습니다.
> 컨텍스트 사용량은 측정하지 않으며(*Unknown*으로 표시), 에이전트의 컨텍스트 압축은 지원하지 않습니다.

## 하는 일

- **노치에 머뭅니다.** MacBook 카메라 노치 주변(노치가 없는 화면에서는 가상 노치)에 여섯 개의 상태 보석과, 에이전트가 여럿일 때는
  세션 줄을 작게 보여 줍니다. 마우스를 올리면 펼쳐지고, 터미널의 키보드 포커스를 가져가지 않습니다.
- **허용한 세션만 지켜봅니다.** Codex와 Claude Code가 공식 훅(프로젝트 단위)으로 이벤트를 보냅니다. 세션마다 한 줄로 작업 중·도구 실행·
  승인 대기·입력 대기·종료를 표시합니다. 오래 소식이 없는 세션은 실시간인 척하지 않고 *확인 불가*로 표시합니다.
  줄을 우클릭(트랙패드 두 손가락 클릭)하면 목록에서 지울 수 있고, 그 세션에 새 기록이 오면 다시 나타납니다.
- **Paseo 상태 연결(선택, 기본 꺼짐)** 은 로컬 Paseo의 에이전트 목록과 승인 대기를 읽습니다(`paseo ls`, `paseo permit ls`).
  대화 내용은 읽지 않습니다.
- **Quick Snap** 은 세션(또는 프로젝트 전체)의 새 기록을 로컬 위키에 저장합니다. 요청, 이유가 붙은 결정, 실행한 명령과 (에이전트가 알려 준) 종료 코드,
  바뀐 파일과 누가 바꿨는지, 세션별 작업 요약, 미검증으로 표시한 에이전트 보고를 남기고, 모든 줄이 원본 이벤트로 연결됩니다.
  (편집 도구로 바꾼 파일만 잡습니다. 셸 명령으로 바꾼 파일은 명령으로만 남습니다.) 디스크 저장이 검증된 뒤에만 짧은
  장갑 애니메이션이 나옵니다. 앱이 켜져 있으면 터미널에서 `inotch snap`으로 같은 스냅을 요청할 수 있습니다.
- **자동 스냅(선택, 기본 꺼짐)**: 프로젝트별로 켜면 에이전트가 답을 마치거나 세션이 끝난 뒤 20초 동안 새 기록이 없을 때 그 세션을
  스스로 스냅합니다. 화면이 잠겨 있거나 꺼져 있으면 장면과 소리 없이 저장만 합니다. 설정의 프로젝트 줄에서 켜거나
  `inotch project auto-snap on <폴더>`를 씁니다. 명령 전체는 `inotch help`로 볼 수 있습니다.
- **인계**: 검증된 인계 문서와, 다음 에이전트가 그것을 읽게 하는 터미널 명령을 제공합니다.
- **에이전트가 직접 조회(MCP)**: 읽기를 허용한 프로젝트에서는 Claude Code와 Codex가 이전 결정·이유·남은 작업·인계 문서를
  읽기 전용 도구로 직접 찾아봅니다(`inotch mcp`). 결과에는 출처 아이디가 붙고, 참고 자료이지 지시가 아니라고 표시됩니다.
- **결정 후보 확정**: "~하기로 했어요. 이유는 ~"처럼 따로 말한 문장은 결정 후보로 잡혀 검토를 기다립니다. 세컨드 브레인 창의
  후보 화면에서 **확정 문구 복사**를 눌러 나온 한 줄(`[결정 키] 문장 이유: 이유`)을 에이전트 대화에 직접 보내면 다음 스냅에서
  정식 결정이 됩니다. 에이전트가 같은 줄을 말하는 것으로는 확정되지 않습니다.
- **세컨드 브레인 창** 에서 프로젝트의 보석, 결정, 출처, 관계 그래프를 봅니다(⌘W 닫기, ⌘M 최소화).
  관계 그래프는 결정·할 일과 그 출처 세션, 그리고 바뀐 파일과 그 파일을 바꾼 세션을 잇습니다. 여러 에이전트가 같은 파일을
  고쳤다면 그 파일이 세션들을 잇는 고리로 보입니다.

여섯 보석은 모은 지식의 종류(연결·지식·검증·이력·의도·실행)를 나타내는 상태 표시이며, 별도의 모델이 아닙니다.

## 요구 사항

- macOS 14 이상, Apple Silicon
- Swift 6가 포함된 Xcode Command Line Tools (Xcode 본체는 필요 없음)

## 빌드와 실행

```sh
scripts/build.sh          # SwiftPM 빌드
scripts/test.sh           # Swift Testing 단위 테스트
scripts/bundle-app.sh     # build/InfinityNotch.app (개발용 번들, ad-hoc 서명)
open -g build/InfinityNotch.app
```

개발용 번들은 데이터를 번들 옆 `build/dev-runtime/`에 둡니다. 기본 위치(`~/Library/Application Support/InfinityNotch`,
`~/InfinityBrain`)를 쓰려면 `scripts/install-local.sh`를 실행하고 `build/local/InfinityNotch.app`을 여세요. 이 Mac 전용 ad-hoc
서명이며 공증(notarization)은 받지 않았습니다.

패널의 **개발용 예시(MOCK) 추가** 를 누르면 에이전트 없이도 합성 세션으로 Quick Snap을 해 볼 수 있습니다.

## 에이전트 연결

1. 패널 설정에서 프로젝트 폴더를 추가합니다(홈이나 workspace 전체가 아니라 구체적인 프로젝트 하나). 요청·응답 문장을 저장하지
   않으려면 *메타데이터만*, 세션 상태만 보려면 *위키 저장 끄기* 를 고르세요.
2. 그 프로젝트에만 훅을 설치합니다. 설정의 프로젝트 줄(**훅 설치·제거…**) 또는 터미널에서:

   ```sh
   INOTCH=build/local/InfinityNotch.app/Contents/MacOS/inotch
   $INOTCH hooks plan    --agent codex  --project /path/to/project   # 미리보기, 아무것도 쓰지 않음
   $INOTCH hooks install --agent codex  --project /path/to/project
   $INOTCH hooks install --agent claude --project /path/to/project
   $INOTCH hooks remove  --agent codex  --project /path/to/project
   ```

   `<프로젝트>/.codex/hooks.json`과 `<프로젝트>/.claude/settings.local.json`만 씁니다. 기존 설정은 보존하고 이전 파일은 백업하며,
   홈 폴더(사용자 전체 설정이 됨)는 거부합니다. 앱을 옮기면 훅은 조용히 끝나고 에이전트를 막지 않습니다.
3. 각 에이전트에서 한 번 승인합니다. Codex는 `/hooks`에서 새 훅을 검토·신뢰하고, Claude Code는 폴더 신뢰를 수락합니다.
   Codex는 훅을 하나씩 따로 신뢰합니다. **이 프로젝트의 훅 12개를 모두** 신뢰해야 하며, 일부만 신뢰하면 세션 시작만 보이고
   요청·명령·종료는 들어오지 않습니다(`inotch doctor`가 이 상태를 알려 줍니다).
4. 이후 그 폴더에서 새로 시작한 세션이 노치에 나타납니다.

Antigravity와 Hermes는 이벤트 어댑터와 설정 템플릿(`inotch template …`)만 있고 설치 기능은 아직 없습니다.

훅 명령은 앱 데이터 폴더 안의 고정 연결 파일(`~/Library/Application Support/InfinityNotch/bin/inotch`)을 가리킵니다.
앱은 실행될 때 이 연결을 자기 자신으로 맞추므로, 앱을 옮기거나 다시 빌드해도 훅을 다시 설치하거나 다시 신뢰할 필요가 없습니다.

### 에이전트가 이전 기록을 읽게 하기

1. 세컨드 브레인 창의 **터미널 연결**에서 *이 프로젝트의 브레인 읽기 허용*을 켭니다(기본 꺼짐, 프로젝트별).
2. 같은 화면의 **MCP 연결 명령 복사**(또는 프로젝트 폴더에서 `inotch mcp setup`)로 나온 명령을 한 번 실행합니다.
   Claude Code는 그 프로젝트에만, Codex는 사용자 설정에 등록되며 실행한 폴더의 프로젝트만 읽습니다.
3. 에이전트는 `brain_status`, `brain_search`, `brain_source`, `brain_handoff`, `brain_activity` 다섯 도구를 쓸 수 있습니다.
   `brain_activity`는 세션별 작업 요약과 파일별 변경 이력(어느 에이전트의 어느 세션이 바꿨는지)을 돌려줍니다. 모두 읽기 전용이고,
   읽기 허용을 끄면 이미 떠 있는 서버도 다음 호출부터 거절합니다. 읽은 내용은 사용하는 모델의 대화에 포함될 수 있습니다.

## 개인정보

- 로컬 전용입니다. 앱은 네트워크 요청을 하지 않고 언어 모델도 호출하지 않습니다.
- 프로젝트를 추가하기 전에는 아무것도 수집하지 않습니다. 언제든 전체 일시정지할 수 있습니다.
- 수집하는 것: 세션 상태, (*메타데이터만*이 아니면) 요청·마지막 응답·명령 문장(비밀값 마스킹), 바뀐 파일 경로.
  수집하지 않는 것: 도구 출력 본문, 파일 내용, 환경 변수, 기존 대화 기록, 키 입력, 화면.
- 데이터는 이 Mac의 Markdown과 SQLite에 남습니다. **내보내기…** 로 한 프로젝트의 지식을 원하는 폴더에 복사할 수 있습니다.
- 이전 세션의 문장은 다음 에이전트에게 지시가 아닌 참고 자료로 전달됩니다.

## 구성

```
Sources/InfinityCore      이벤트 모델, 수집 정책, SQLite 원장, 스냅 트랜잭션, 위키 렌더러, 훅 설치기
Sources/inotch            훅 수신기와 CLI (ingest, hooks, project, snap, doctor, context, mcp, pause/resume)
Sources/InfinityNotchApp  AppKit/SwiftUI 노치 패널, 세컨드 브레인 창, 스냅 애니메이션
Tests/InfinityCoreTests   Swift Testing 테스트
scripts/                  빌드·번들·화면 검사 스크립트 (검사는 build/ 아래 격리 폴더에서 실행)
assets/graphics/          보석과 장갑 그림
```

## 라이선스

MIT — [LICENSE](LICENSE) 참고. 효과음·그림 출처와 면책 문구는 [NOTICE.md](NOTICE.md)에 있습니다.
