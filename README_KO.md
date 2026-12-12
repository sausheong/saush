# Saush 2.0.0

Saush는 iPhone과 iPad에서 사용할 수 있는 무료 오픈 소스 SSH·SFTP 터미널입니다. 기기에서 64비트 Debian 13(ARM64)을 실행하며 Bash, Git, OpenSSH와 코딩 도우미 Hand를 제공합니다.

## 시작하기

- **SSH** — **… → Sessions → +** 에서 서버를 등록하거나 터미널에서 `ssh user@host`를 실행하세요.
- **SFTP** — **Sessions** 에서 서버 옆의 **… → Browse Files** 를 선택하세요.
- **파일 전송** — 도구 막대의 **…** 에서 **Import from Files…** 또는 **Export a File…** 을 선택하세요. 가져온 파일은 `/root/Imports`에 저장됩니다.
- **웹 미리보기** — Debian에서 서버를 시작하고 지구본 아이콘을 누르세요. 상단 주소창에 `127.0.0.1:8080`과 같은 주소를 입력하세요. 테스트하는 동안 Saush를 화면에 열어 두세요.

## 로컬 Debian 환경

Saush 2.0.0의 로컬 환경은 Debian 13(ARM64)만 지원합니다. 로컬 탭에서 다음 명령으로 아키텍처를 확인하고 Python 3을 설치할 수 있습니다.

```sh
dpkg --print-architecture
apt update
apt install python3
```

## Hand

**… → Settings → Hand Settings** 에서 사용할 서비스의 API 주소와 모델 ID를 입력하고, 필요한 경우 API 키를 추가하세요. 작업 폴더에서 `hand`를 실행하세요.

기본 설정에서는 Hand가 승인 없이 명령을 실행하고 파일을 수정할 수 있습니다. 작업을 먼저 검토하려면 `hand --dangerously-skip-permissions=false`로 시작하세요. 대화와 파일 내용, 명령 출력이 선택한 서비스로 전송될 수 있습니다.

[사용법과 빌드 방법(영문)](README.md) · [개인정보 처리방침(영문)](PRIVACY.md)
