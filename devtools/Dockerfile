FROM hadolint/hadolint:latest-alpine AS hadolint

FROM node:26-alpine AS node-lts

FROM docker:cli

RUN apk add --no-cache \
    bash \
    docker-cli-compose \
    libatomic \
    libstdc++ \
    py3-pip \
    shellcheck \
    shfmt \
  && pip install --break-system-packages --no-cache-dir yamllint

# 公式イメージから Node.js と同梱の npm を取り込み、LTS のメジャーを固定する。
COPY --from=node-lts /usr/local/bin/node /usr/local/bin/node
COPY --from=node-lts /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm

RUN ln -s node /usr/local/bin/nodejs \
  && ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
  && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
  && npm install --global markdownlint-cli2 prettier

COPY --from=hadolint /bin/hadolint /usr/local/bin/hadolint

WORKDIR /workspace

CMD ["bash"]
