#!/usr/bin/env bash

set -Eeuo pipefail

APP_NAME="persist"
APP_DIR="$HOME/opt/$APP_NAME"
REPO_URL="git@github.com:someonewhoexists1210/PersistApi.git"
BRANCH="main"

echo "======================================"
echo " Bootstrapping $APP_NAME"
echo "======================================"


# --------------------------------------------------
# 1. Check that we're running as root
# --------------------------------------------------

if [ "$EUID" -ne 0 ]; then
    echo "Run this script as root:"
    echo "sudo bash deploy/bootstrap.sh"
    exit 1
fi


# --------------------------------------------------
# 2. Update Ubuntu
# --------------------------------------------------

echo "==> Updating system packages"

apt-get update
apt-get upgrade -y


# --------------------------------------------------
# 3. Install basic packages
# --------------------------------------------------

echo "==> Installing required packages"

apt-get install -y \
    ca-certificates \
    curl \
    git \
    ufw


# --------------------------------------------------
# 4. Install Docker
# --------------------------------------------------

echo "==> Installing Docker"

if ! command -v docker >/dev/null 2>&1; then
    curl -fsSL https://get.docker.com | sh
fi

systemctl enable docker
systemctl start docker


# --------------------------------------------------
# 5. Configure firewall
# --------------------------------------------------

echo "==> Configuring firewall"

ufw allow OpenSSH
ufw allow 80/tcp
ufw allow 443/tcp

ufw --force enable


# --------------------------------------------------
# 6. Create application directory
# --------------------------------------------------

echo "==> Creating application directory"

mkdir -p "$APP_DIR"


# --------------------------------------------------
# 7. Clone repository
# --------------------------------------------------

if [ ! -d "$APP_DIR/.git" ]; then

    echo "==> Cloning repository"

    git clone \
        --branch "$BRANCH" \
        "$REPO_URL" \
        "$APP_DIR"

else

    echo "==> Repository already exists"

    cd "$APP_DIR"

    git fetch origin
    git checkout "$BRANCH"
    git pull --ff-only origin "$BRANCH"

fi


# --------------------------------------------------
# 8. Check production environment
# --------------------------------------------------

if [ ! -f "$HOME/.env" ]; then

    echo
    echo "ERROR: $HOME/.env does not exist."
    echo
    echo "Create the production .env file first."
    echo
    exit 1

fi

cp "$HOME/.env" "$APP_DIR/.env"


# --------------------------------------------------
# 9. Install systemd service
# --------------------------------------------------

echo "==> Installing systemd service"

cp \
    "$APP_DIR/deploy/$APP_NAME.service" \
    /etc/systemd/system/$APP_NAME.service

systemctl daemon-reload

systemctl enable $APP_NAME


# --------------------------------------------------
# 10. Build Docker images
# --------------------------------------------------

cd "$APP_DIR"

echo "==> Building Docker images"

docker compose build
docker compose build syzygy


# --------------------------------------------------
# 10.5. Download tablebases into the syzygy volume
# --------------------------------------------------

echo "==> Downloading Syzygy tablebases"

docker compose run --rm syzygy


# --------------------------------------------------
# 11. Start PostgreSQL
# --------------------------------------------------

echo "==> Starting PostgreSQL"

docker compose up -d db

DB_CONTAINER=$(
    docker compose ps -q db
)
# --------------------------------------------------
# 12. Wait for PostgreSQL
# --------------------------------------------------

echo "==> Waiting for PostgreSQL"

while true; do

    STATUS=$(
        docker inspect \
            --format='{{.State.Health.Status}}' \
            "$DB_CONTAINER"
    )

    case "$STATUS" in

        healthy)
            echo "==> PostgreSQL is healthy"
            break
            ;;

        unhealthy)
            echo "ERROR: PostgreSQL became unhealthy"
            docker compose logs db
            exit 1
            ;;

        *)
            echo "PostgreSQL status: $STATUS"
            sleep 2
            ;;

    esac

done

# --------------------------------------------------
# 15. Start the entire application
# --------------------------------------------------

echo "==> Starting application"

systemctl start $APP_NAME


# --------------------------------------------------
# 16. Show status
# --------------------------------------------------

echo
echo "======================================"
echo " Deployment complete"
echo "======================================"

systemctl status $APP_NAME --no-pager

docker compose ps