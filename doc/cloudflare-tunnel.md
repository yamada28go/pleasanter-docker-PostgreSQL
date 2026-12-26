## Cloudflare Tunnel で公開する

[Cloudflare Tunnel 用の追加 Compose 定義](../docker-compose.cloudflare-tunnel.yml)を使うと、Cloudflare 側の公開ホスト名から Pleasanter へ転送できます。`cloudflared` は `pleasanter-web` のネットワーク名前空間を共有し、`127.0.0.1:8080` に接続します。Pleasanter はループバックから届く `X-Forwarded-Proto` を使い、HTTPS のログイン URL を生成します。

## 事前条件

- Cloudflare で管理しているドメインと、その中で使用する公開ホスト名があること
- [README の起動手順](../readme.md#最短起動手順)に沿って DB の初期化とローカルでのログインを済ませ、初期管理者パスワードを変更していること
- Docker ホストから Cloudflare 宛ての TCP と UDP の `7844` に外向き接続できること。[Cloudflare のファイアウォール要件](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/configure-tunnels/tunnel-with-firewall/)

Cloudflare への外向き接続を使うため、ホスト側の 80/tcp と 443/tcp の開放は不要です。

## 1. トンネルを作成してトークンを保存する

1. Cloudflare ダッシュボードの **Networking → Tunnels** でトンネルを作成します。[Cloudflare Tunnel の作成手順](https://developers.cloudflare.com/tunnel/get-started/)
2. **Overview → Tunnel token** からトンネルトークンの値をコピーします。Docker 向けのインストールコマンドが表示される場合は、`--token` に続く値を使います。[トークンの取得手順](https://developers.cloudflare.com/tunnel/reference/tunnel-tokens/)
3. リポジトリ直下に `.cloudflared` ディレクトリを作成し、`.cloudflared/tunnel-token` にトークンの値だけを保存します。ファイル名は拡張子なしで、UTF-8 の BOM なしにします。

`.cloudflared/` は Git の追跡対象外です。Linux ではディレクトリの権限を `700`、トークンファイルの権限を `644` にすると、ホストの他のユーザーからファイルを保護しながら、コンテナ内の非 root ユーザーがファイルを読めます。

## 2. トンネル用サービスを起動する

リポジトリ直下で実行します。以降、Pleasanter を Compose で更新するときも、この追加定義を指定します。

```bash
docker compose -f docker-compose.yml -f docker-compose.cloudflare-tunnel.yml up -d cloudflared
docker compose -f docker-compose.yml -f docker-compose.cloudflare-tunnel.yml logs --tail 50 cloudflared
```

## 3. 公開ルートを設定する

利用者を限定する場合は、公開ルートを追加する前に、公開ホスト名を保護する Cloudflare Access アプリと許可ポリシーを作成します。[Cloudflare Access の設定手順](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/self-hosted-public-app/)

ダッシュボードでトンネルが `Healthy` になったら、**Routes → Add route → Published application** で次の項目を設定します。[公開ルートの設定手順](https://developers.cloudflare.com/tunnel/get-started/#publish-an-application)

| 項目        | 設定値                        |
| ----------- | ----------------------------- |
| Hostname    | `pleasanter.example.com` など |
| Service URL | `http://127.0.0.1:8080`       |

## 4. アクセス確認

- 公開ホスト名の `https://` URL を開き、ログイン画面とログイン後の遷移を確認します。
- Docker ホスト上で Pleasanter の動作を確認する場合は、`http://localhost:50001/` を開きます。

通知やリマインダーのリンクに公開ホスト名を使う場合は、`Service.json` の `AbsoluteUri` を設定します。[Pleasanter Web の設定を上書きする](./pleasanter-service-settings.md)

公開 URL が `502` を返す場合は、Service URL と `pleasanter-web` の起動状態を確認します。

```bash
docker compose -f docker-compose.yml -f docker-compose.cloudflare-tunnel.yml ps
```

## トンネルを停止する

トンネルだけを停止する場合は、次のコマンドを使います。

```bash
docker compose -f docker-compose.yml -f docker-compose.cloudflare-tunnel.yml stop cloudflared
```
