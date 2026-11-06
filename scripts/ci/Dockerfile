# CI 构建环境：仓库自带的 MoonBit 工具链镜像。
#
# 由 .cnb.yml 的 docker.build 引用。CNB 首次按此 Dockerfile 构建，
# 之后把镜像缓存进本仓库制品库（dockerfile-caches），按内容哈希复用：
# 后续流水线直接拉缓存镜像，不再每次安装 moonbit。
#
# 工具链版本与主线 CI 已验证通过的安装方式一致（官方 install/unix.sh），
# 不依赖任何第三方预装镜像。moon 的 linux-x86_64 产物是 glibc 的，故用
# debian 基础镜像；生成器脚本会调用 moon fmt，所以它必须在 PATH 上。
FROM debian:stable-slim

RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      ca-certificates curl git nodejs npm \
 && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash

ENV PATH=/root/.moon/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
