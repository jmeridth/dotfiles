#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"

source "$SCRIPT_DIR/detect-os.sh"

if [[ "$OS_TYPE" == "Darwin" ]]; then
  # Install Xcode command line tools if needed
  if ! xcode-select -p >/dev/null 2>&1; then
    echo "Installing xcode command line tools ..."
    xcode-select --install
  fi

  # Install Homebrew if needed
  if ! command -v brew >/dev/null 2>&1; then
    echo "Installing Homebrew ..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  fi

  # Build combined Brewfile based on hostname
  TMPFILE="$(mktemp)"
  cat "$REPO_DIR/Brewfile" > "$TMPFILE"

  if [[ "$HOSTNAME_TYPE" == "work" ]]; then
    echo "" >> "$TMPFILE"
    cat "$REPO_DIR/Brewfile.work" >> "$TMPFILE"
  fi

  if [[ "$HOSTNAME_TYPE" == "personal" ]]; then
    echo "" >> "$TMPFILE"
    cat "$REPO_DIR/Brewfile.personal" >> "$TMPFILE"
  fi

  # zshrc sets HOMEBREW_NO_AUTO_UPDATE, so refresh the index explicitly.
  echo "Updating Homebrew ..."
  brew update

  echo "Installing Homebrew taps, packages, and casks ..."
  brew bundle --upgrade --file="$TMPFILE"
  rm -f "$TMPFILE"

elif [[ "$IS_DEBIAN" == true ]]; then
  # Install Homebrew if needed
  if ! command -v brew >/dev/null 2>&1; then
    echo "Installing Homebrew ..."
    # Ignore global/system git config so GitHub https settings don't break the installer's clones
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  fi

  # A fresh Linux Homebrew install isn't on PATH yet
  if ! command -v brew >/dev/null 2>&1 && [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then
    eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
  fi

  # Add the 1Password apt repository if needed (1password-cli isn't in Ubuntu's repos)
  # Match on the URL so a repo already defined under another file name is left alone
  if ! grep -rqs "downloads.1password.com" /etc/apt/sources.list /etc/apt/sources.list.d/; then
    echo "Adding 1Password apt repository ..."
    OP_KEY_FPR="3FEF9748469ADBE15DA7CA80AC2D62742012EA22"
    OP_KEY_ID="AC2D62742012EA22"
    OP_KEY_TMP="$(mktemp)"
    OP_POL_TMP="$(mktemp)"
    ARCH="$(dpkg --print-architecture)"
    curl -fsSL https://downloads.1password.com/linux/keys/1password.asc -o "$OP_KEY_TMP"
    curl -fsSL https://downloads.1password.com/linux/debian/debsig/1password.pol -o "$OP_POL_TMP"
    if ! gpg --show-keys --with-colons "$OP_KEY_TMP" | grep -q "^fpr:::::::::$OP_KEY_FPR:"; then
      echo "1Password apt key fingerprint mismatch. Aborting." >&2
      rm -f "$OP_KEY_TMP" "$OP_POL_TMP"
      exit 1
    fi
    sudo gpg --dearmor --batch --yes --output /usr/share/keyrings/1password-archive-keyring.gpg "$OP_KEY_TMP"
    sudo mkdir -p "/etc/debsig/policies/$OP_KEY_ID" "/usr/share/debsig/keyrings/$OP_KEY_ID"
    sudo install -m 0644 "$OP_POL_TMP" "/etc/debsig/policies/$OP_KEY_ID/1password.pol"
    sudo gpg --dearmor --batch --yes --output "/usr/share/debsig/keyrings/$OP_KEY_ID/debsig.gpg" "$OP_KEY_TMP"
    rm -f "$OP_KEY_TMP" "$OP_POL_TMP"
    # Write the source last so a failed run retries the whole block
    echo "deb [arch=$ARCH signed-by=/usr/share/keyrings/1password-archive-keyring.gpg] https://downloads.1password.com/linux/debian/$ARCH stable main" |
      sudo tee /etc/apt/sources.list.d/1password.list >/dev/null
  fi

  # Docker Engine from Docker's apt repo. Ubuntu derivatives set UBUNTU_CODENAME.
  DOCKER_DISTRO=""
  DOCKER_SUITE=""
  if [[ -n "${UBUNTU_CODENAME:-}" ]]; then
    DOCKER_DISTRO="ubuntu"
    DOCKER_SUITE="$UBUNTU_CODENAME"
  elif [[ "$DISTRO_ID" == "debian" ]]; then
    DOCKER_DISTRO="debian"
    DOCKER_SUITE="$VERSION_CODENAME"
  fi

  DOCKER_PACKAGES=()
  if [[ -n "$DOCKER_DISTRO" ]]; then
    echo "Adding Docker apt repository ..."
    DOCKER_KEY_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
    DOCKER_KEY_TMP="$(mktemp)"
    sudo apt install -y ca-certificates curl gnupg
    curl -fsSL "https://download.docker.com/linux/$DOCKER_DISTRO/gpg" -o "$DOCKER_KEY_TMP"
    if ! gpg --show-keys --with-colons "$DOCKER_KEY_TMP" | grep -q "^fpr:::::::::$DOCKER_KEY_FPR:"; then
      echo "Docker apt key fingerprint mismatch. Aborting." >&2
      rm -f "$DOCKER_KEY_TMP"
      exit 1
    fi
    sudo install -m 0755 -d /etc/apt/keyrings
    sudo install -m 0644 "$DOCKER_KEY_TMP" /etc/apt/keyrings/docker.asc
    rm -f "$DOCKER_KEY_TMP"
    sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null <<EOF
Types: deb
URIs: https://download.docker.com/linux/$DOCKER_DISTRO
Suites: $DOCKER_SUITE
Components: stable
Signed-By: /etc/apt/keyrings/docker.asc
EOF
    DOCKER_PACKAGES=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
  else
    echo "No Docker apt repository for $DISTRO_ID. Skipping Docker."
  fi

  echo "Updating apt ..."
  sudo apt update -y

  echo "Installing Linux packages ..."
  sudo apt install -y \
    1password-cli \
    build-essential \
    cmake \
    curl \
    gcc \
    gh \
    jq \
    neovim \
    python-dev-is-python3 \
    shellcheck \
    tmux \
    yq \
    zsh \
    "${DOCKER_PACKAGES[@]}"

  # The docker group grants root-equivalent access. Takes effect on next login.
  if [[ ${#DOCKER_PACKAGES[@]} -gt 0 ]] && ! id -nG "$USER" | grep -qw docker; then
    sudo usermod -aG docker "$USER"
    echo "Added $USER to the docker group. Log out and back in to use docker without sudo."
  fi

  echo "Updating Homebrew ..."
  brew update

  brew bundle --upgrade --file="$REPO_DIR/Brewfile.linux"

else
  echo "Unsupported OS. Skipping package installation."
fi
