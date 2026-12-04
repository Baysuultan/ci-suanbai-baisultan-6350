# Ранбук: как поднять платформу, снять доказательства и всё снести

Вариант: `ci-suanbai-baisultan-6350`, us-east-1, AWS Free plan (кредиты). Главное правило: **после каждой сессии `terraform destroy`** — платформа стоит ≈ $0.21/час. Никогда не переходи на Paid plan и не коммить ключи, пароли, email.

Скриншоты складывай в `docs/evidence/` с префиксом в имени (`ci-suanbai-baisultan-6350-<что>.png`) — на каждом скрине должен быть виден префикс.

## 0. Один раз: подготовка аккаунта и bootstrap

1. В консоли AWS: MFA на root, IAM-пользователь для работы (Access key только у тебя на ноутбуке, `aws configure`), Free Tier alerts включены.
2. Поставь на ноутбук: AWS CLI v2, Session Manager plugin, Terraform ≥ 1.10, kubectl, jq, k6.
3. Bootstrap (state-бакет, ECR, OIDC-роль для GitHub, SNS, Budget $40):
   ```bash
   cd terraform/bootstrap
   export TF_VAR_alert_email="твой@email"   # не коммить
   terraform init && terraform apply
   terraform output github_deploy_role_arn
   ```
   Подтверди подписку SNS из письма. В GitHub → Settings → Secrets and variables → Actions → **Variables**: `AWS_ROLE_ARN` = вывод выше. Пуш в `main` теперь собирает образ и кладёт в ECR.
4. `APP_OWNER` в `k8s/app/configmap.yaml` уже заполнен: Suanbay Baysultan (67692).

## 1. Каждая сессия: поднять

```bash
cd terraform
terraform init
time terraform apply          # ≈ 6–8 мин; время запиши для раздела 11
```
Подожди ещё ≈ 5 мин, пока VM докачают пакеты (лог: `/var/log/ci-suanbai-baisultan-6350-bootstrap.log` через Session Manager).

Деплой: в GitHub Variables поставь `DEPLOY_ENABLED=true` и перезапусти последний прогон `ci` на `main` (Actions → ci → Re-run all jobs). Или руками: `scripts/ci/deploy.sh <ecr-url>:<sha>`.

Проверка: `curl -k $(terraform output -raw app_url)/info`.

kubectl: `source scripts/kube-tunnel.sh`, дальше обычные команды.

## 2. Доказательства по разделам отчёта

| Раздел | Что сделать |
|---|---|
| 3 Сеть | Скрин VPC/подсетей/route tables/SG/NACL. С ноутбука: `nc -zv -w5 <публичный IP ALB> 3306` → timeout (у БД нет публичного IP, а ALB слушает только 80/443). Из public-подсети: запусти временную t3.micro в public-a, тот же `nc` → timeout (SG/NACL), удали VM. |
| 4 Compute/k8s | Session Manager на ноду и MySQL: `systemctl status k3s-agent` / `mysql`, `sudo ss -tulpn`. `kubectl get nodes -L topology.kubernetes.io/zone`, `kubectl -n campus get pods -o wide`, `kubectl -n campus get hpa`. |
| 4 Rollout/rollback | Сделай коммит в `main` → новый тег → `kubectl -n campus rollout history deploy/campus-app`. Во время раскатки держи `k6`/цикл `curl` — 0 ошибок. Actions → rollback → Run. |
| 4/13 Учения | `scripts/drills/zone-drill.sh us-east-1b --remove-subnet`, `scripts/drills/self-healing.sh`. |
| 5 Нагрузка | `k6 run -e BASE_URL=$(terraform output -raw app_url) scripts/k6/spike.js`, параллельно `kubectl -n campus get hpa -w`, `kubectl get nodes -w`. Скрины дашборда CloudWatch и Grafana. |
| 6 Storage | Настройки бакета, `aws s3api get-bucket-lifecycle-configuration --bucket ci-suanbai-baisultan-6350-files`. Presigned URL: создать POI, загрузить файл, `curl -k "$URL/api/items/1/attachment/url?ttl=30"` → скачать по ссылке (200) → подождать 30 с → снова (403 `Request has expired`). Снапшоты: `aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=ci-suanbai-baisultan-6350`. |
| 7 БД | `scripts/drills/db-checks.sh` (репликация, политика паролей, отказы ролей), `scripts/drills/db-restore-test.sh`, `scripts/drills/db-failover.sh`. ClickHouse: Session Manager → `clickhouse-client -q "SELECT action, count() FROM campus.events GROUP BY action"`. |
| 8 IAM | Скрин политик ролей `…-k3s-agent-role`, `…-mysql-role`, `…-github-deploy`. На ноде: `sudo ls -l /etc/rancher/k3s/token` (0400). В поде: `kubectl -n campus exec deploy/campus-app -- ls -l /run/secrets/campus`. |
| 9/10 CI | Скрин зелёного прогона и прогона, который упал на проверке (например, временно добавить фейковый ключ в ветке → gitleaks красный). Отчёты Trivy из логов. |
| 12 Мониторинг | `kubectl apply -f k8s/monitoring/kube-prometheus-stack.yaml`, через 3 мин `kubectl apply -k k8s/monitoring/`, `kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80` (пароль в SSM `/ci-suanbai-baisultan-6350/app/grafana_admin_password`). Fluent Bit: `kubectl apply -f k8s/logging/fluent-bit.yaml`. Аларм ALARM→OK: k6 нагрузит CPU > 70 %. Logs Insights → Saved queries → `follow-request-id` с id из заголовка `x-request-id`. |
| 13 Стоимость | Pricing Calculator (24/7) скрин, Cost Explorer за период, Budgets. В конце — destroy и скрин пустого Resource Groups/Tag Editor по тегу Project. |

## 3. Failback после учения с БД

После `db-failover.sh` старый primary отстал, а реплики больше нет. Для учебного стенда проще всего в конце сессии сделать `terraform destroy`, а в следующей — `apply` (пустая БД) или `apply` + восстановление из последнего бэкапа в S3. Если нужно продолжить в той же сессии: пересоздай обе MySQL-машины (`terraform apply -replace='module.database.aws_instance.mysql["primary"]' -replace='module.database.aws_instance.mysql["replica"]'`) и залей последний дамп на новый primary.

## 4. Конец сессии

```bash
scripts/kube-tunnel.sh close
cd terraform && terraform destroy
```
В GitHub Variables выставь `DEPLOY_ENABLED=false`. Bootstrap не трогай (он почти бесплатный).
