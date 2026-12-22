# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

# Runs the setup of this checkout the way the dev, dev-lite and debug images of
# this-is-tobi/tools do (docker/utils/<image>/Dockerfile there): Debian, a user that
# is not root, no terminal. Nothing is published, a build that succeeds is the test.
#
#   docker build -f ci/Dockerfile --build-arg FLAGS="-p base -d -c -l" .

FROM docker.io/debian:13@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y git openssl ssh sudo zsh \
  && useradd -ms /bin/zsh tobi \
  && echo "tobi ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/tobi \
  && chmod 440 /etc/sudoers.d/tobi

ENV USER=tobi HOME=/home/tobi
USER tobi
WORKDIR /home/tobi
COPY --chown=tobi . dotfiles

ARG FLAGS
ARG DEVOPS_CATEGORIES=all
# The token raises the GitHub API limit mise is under, a build without it works too
RUN --mount=type=secret,id=github_token,mode=0444 \
  export GITHUB_TOKEN="$(cat /run/secrets/github_token 2> /dev/null || true)" DEVOPS_CATEGORIES \
  && touch .zshrc \
  && ./dotfiles/setup/setup-debian.sh $FLAGS

RUN ./dotfiles/ci/check-install.sh
