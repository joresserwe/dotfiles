# Codex 설정

[AGENTS.md](AGENTS.md)는 세션 시작 시 읽는 전역 지침이다. 작업별 검토 사례는 [GOTCHAS.md](GOTCHAS.md)에 주제별로 모아 둔다. 새 사례는 해당 절에 추가한다. 변경된 전역 지침은 새 세션에서 확인한다. `codex debug prompt-input`으로 모델에 전달되는 내용을 로컬에서 볼 수 있다.

기본 모델은 [config.toml](config.toml)의 `gpt-6.3-astra` + `high`다. `astra-readonly`는 `gpt-6.3-astra` + `medium`으로 실행하며 `read-only` 샌드박스, `approval_policy = "never"`, `agents.enabled = false`를 적용한다. 위임 기본값은 읽기 전용 조사용 Sol이다. 확정된 단순 수정에는 Luna를 쓰고 Terra는 명시 요청에만 쓴다. 역할별 모델과 추론 수준은 [agents/](agents/)에서 관리한다.

macOS와 WinOS(WSL) 모두 Catppuccin Mocha 테마와 [상태줄](statusline.py)을 쓴다. 실험 기능인 Custom status line과 로컬 Python MCP 서버 `mocha`로 모델·추론 수준, 현재 폴더, Git 브랜치, 컨텍스트 사용률과 토큰 수를 표시한다. 비용과 5시간·7일 사용률은 Codex가 값을 제공할 때만 보인다. 기본 상태줄은 `/statusline`에서 다시 선택할 수 있다.

대화형 zsh에서 [hangul-pty](../bin/hangul-pty)는 한글 입력을 보정하고 `codex`를 실행할 때만 [화면 출력 필터](pty_output.py)를 불러온다. 필터는 Codex 0.177의 RGB·256색 출력에서 입력창 구분선과 민트색 `❯`를 표시하고 사용자 메시지의 회색 배경을 지운다.

WinOS에서는 Windows Terminal의 Ubuntu 프로필에서 WSL 쪽 dotfiles를 사용한다. 기존 설치를 갱신한 뒤에는 두 환경 모두 `bash "$DOTFILES_PATH/codex/install.sh"`로 설정을 동기화하고 Codex를 다시 실행한다.

프로필을 직접 실행할 때는 다음처럼 쓴다.

```sh
codex -p luna
codex -p terra
codex -p sol
codex -p astra-readonly
```

모델 이름을 지시문에 적는 것만으로 현재 부모 세션의 모델이 바뀌지는 않는다. 실제 라우팅이 불가능한 환경에서는 `-p` 명령을 사용한다. `codex/config.toml`은 저장소가 관리하는 기본값 템플릿이다. 설정 병합에는 Python 3.11 이상(`tomllib`)이 필요하다. `bash codex/install.sh`를 다시 실행하면 Codex 설정 루트에 유효 설정을 동기화하며, 기존 프로젝트 신뢰·로컬 TUI 항목 같은 머신별 값은 보존한다.

Codex 홈은 XDG 데이터 루트 `${XDG_DATA_HOME:-$HOME/.local/share}/codex` 하나다(`.zshenv`의 `CODEX_HOME`). `config.toml`은 머신별 값을 보존하기 위해 유효 설정을 생성하고, 프로필·공통 `AGENTS.md`·커스텀 스킬·hook은 개별 심볼릭 링크한다. 커스텀 스킬은 native `codex/skills` 경로에서 발견되며, 기존 `~/.agents/skills`의 원본 링크는 확인 후 정리한다. 인증·세션과 시스템 스킬이 있는 디렉터리 전체는 교체하지 않는다. 커스텀 스킬은 `$implement`, `$review`, `$shared-skills`, `$commit`, `$dotfiles-manager`처럼 호출한다.

`PostToolUse`의 `apply_patch` hook은 추가된 주석 줄만 보고 `AGENTS.md`의 주석 규칙을 짧게 환기한다. 저장소 전체 diff·테스트·모델 호출을 하지 않고, 주석이 없으면 조용히 종료한다. hook은 advisory라서 주석을 삭제하거나 쓰기를 차단하지 않는다. 처음 실행할 때 native hook 신뢰를 요청하면 정확한 로컬 hook 경로와 내용을 확인한 뒤 일반 `/hooks` UI에서 신뢰한다. 우회 플래그로 신뢰하지 않는다.

공통 스킬 원본은 저장소의 `skills/`에 있으며 `claude/skills/`, `codex/skills/`, `antigravity/skills/`의 상대 디렉터리 링크를 통해 세 도구에서 함께 사용한다. Claude와 Antigravity에서도 `commit`, `dotfiles-manager`, `implement`, `review`, `shared-skills` 이름을 사용한다. 공통 기본 규칙은 `claude/CLAUDE.md`, `codex/AGENTS.md`, `antigravity/AGENTS.md`에 같은 작업에서 반영하며 제품 전용 설정은 분리한다.

Claude Code는 `bin/codex-task`로 Codex를 subagent처럼 위임 실행한다(Claude 전용 `claude/skills/codex`). 기본은 `sol` read-only이고 `-m astra`로 복잡한 작업을, `-w`로 현재 tracked 상태(미커밋 변경 포함)에서 만든 별도 worktree 쓰기를 한다. 위임 실행은 `approval_policy = "never"`, `agents.enabled = false`로 고정하며 Luna는 쓰지 않는다(단순 작업은 Claude Sonnet subagent). 후속 지시는 `resume`, 결과 반영은 `diff`/`apply`, 정리는 `clean`이고 상태는 `$XDG_STATE_HOME/codex-task/`에 남는다.
