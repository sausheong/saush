# Saush 2.0.0

Saush は iPhone と iPad で使える無料のオープンソース SSH・SFTP ターミナルです。端末上で 64 ビット版 Debian 13（ARM64）が動作し、Bash、Git、OpenSSH、コーディングアシスタントの Hand が使えます。

## はじめに

- **SSH** — **… → Sessions → +** で接続先を登録するか、ターミナルで `ssh user@host` を実行します。
- **SFTP** — **Sessions** で接続先の横にある **… → Browse Files** を選びます。
- **ファイルの受け渡し** — ツールバーの **…** から **Import from Files…** または **Export a File…** を選びます。読み込んだファイルは `/root/Imports` に保存されます。
- **ウェブプレビュー** — Debian でサーバーを起動し、地球のアイコンをタップします。上部のアドレス欄に `127.0.0.1:8080` などの接続先を入力します。テスト中は Saush を前面に表示してください。

## ローカルの Debian 環境

Saush 2.0.0 のローカル環境は Debian 13（ARM64）のみです。ローカルタブで次のコマンドを実行すると、アーキテクチャを確認し、Python 3 をインストールできます。

```sh
dpkg --print-architecture
apt update
apt install python3
```

## Hand

**… → Settings → Hand Settings** で、利用するプロバイダーの API エンドポイント、モデル ID、必要に応じて API キーを設定します。作業フォルダーで `hand` を実行します。

初期設定では Hand が確認なしでコマンドを実行し、ファイルを変更できます。操作ごとに確認するには `hand --dangerously-skip-permissions=false` で起動します。会話やファイルの内容、コマンドの出力が選択したプロバイダーに送信されることがあります。

[使い方とビルド手順（英語）](README.md) · [プライバシーポリシー（英語）](PRIVACY.md)
