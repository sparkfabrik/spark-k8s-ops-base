# You can find the list of the available tags here:
# https://console.cloud.google.com/artifacts/docker/google.com:cloudsdktool/us/gcr.io/google-cloud-cli

ARG CLOUD_SDK_VERSION=594.0.0-alpine
ARG AWS_CLI_VERSION=2.41.1
ARG ALPINE_VERSION=3.23

# To fetch the right alpine version use:
# docker run --rm --entrypoint ash eu.gcr.io/google.com/cloudsdktool/google-cloud-cli:${CLOUD_SDK_VERSION} -c 'cat /etc/issue'
# Check the available version here: https://github.com/sparkfabrik/docker-alpine-aws-cli/pkgs/container/docker-alpine-aws-cli

FROM ghcr.io/sparkfabrik/docker-alpine-aws-cli:${AWS_CLI_VERSION}-alpine${ALPINE_VERSION} AS awscli

# Build go binaries for the target architecture
FROM golang:1.27-alpine AS gobinaries

ARG TARGETOS
ARG TARGETARCH

# https://github.com/jrhouston/tfk8s
ENV TFK8S_VERSION=0.1.10 \
    GOOS=${TARGETOS} \
    GOARCH=${TARGETARCH}
RUN apk --no-cache add git && \
    go install github.com/jrhouston/tfk8s@v${TFK8S_VERSION}

FROM eu.gcr.io/google.com/cloudsdktool/google-cloud-cli:${CLOUD_SDK_VERSION}

# Build target arch passed by BuildKit
ARG TARGETARCH

# Add empty healthcheck. This docker image is mainly used as a CLI.
HEALTHCHECK NONE

ENV CLOUDSDK_COMPUTE_REGION=europe-west1-b

# NOTE: you can check which is the latest stable kubeclt version with:
# curl -s https://storage.googleapis.com/kubernetes-release/release/stable.txt
# https://github.com/docker/compose/releases
# https://docs.docker.com/compose/install/#install-compose-on-linux-systems

# Install additional components.
# NOTES: cosign is needed to install OpenTofu.
# NOTES: python3 and py3-pip are installed explicitly because the gcloud alpine
# base image no longer ships a system python3 (only its bundled interpreter).
RUN apk --no-cache add vim tmux curl wget less make bash \
    bash-completion util-linux pciutils usbutils coreutils binutils \
    findutils grep gettext docker mandoc ncurses jq bat \
    openssl git unzip mysql-client yq cosign postgresql16-client \
    mariadb-connector-c just bind-tools su-exec python3 py3-pip py3-yaml socat && \
    python3 -c 'import yaml; print("PyYAML", yaml.__version__)' && \
    socat -V | head -2

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Add additional components to Gcloud SDK.
RUN gcloud components install app-engine-java beta gke-gcloud-auth-plugin

# Install AWS CLI v2 using the binary builded in the awscli stage
COPY --from=awscli /usr/local/aws-cli/ /usr/local/aws-cli/
RUN ln -s /usr/local/aws-cli/v2/current/bin/aws /usr/local/bin/aws \
    && ln -s /usr/local/aws-cli/v2/current/bin/aws_completer /usr/local/bin/aws_completer

# Install tfk8s copying the binary from the gobinaries stage
COPY --from=gobinaries /go/bin/tfk8s /usr/local/bin/tfk8s
RUN chmod +x /usr/local/bin/tfk8s

# Use the gke-auth-plugin to authenticate to the GKE cluster.
ENV USE_GKE_GCLOUD_AUTH_PLUGIN=true

# Centralized network tool flags
ENV CURL_DEFAULT_FLAGS="--retry 3 --retry-delay 1 --retry-connrefused --max-time 20 --connect-timeout 15" \
    WGET_DEFAULT_FLAGS="--retry-connrefused --waitretry=1 --read-timeout=20 --timeout=15 -t 3"

# Install kubectl
ENV KUBECTL_STABLE_VERSION=1.37
RUN STABLE_VERSION=$(curl ${CURL_DEFAULT_FLAGS} -fsSL "https://dl.k8s.io/release/stable-${KUBECTL_STABLE_VERSION}.txt") && \
    echo "Installing kubectl ${STABLE_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${STABLE_VERSION}/bin/linux/${TARGETARCH}/kubectl" && \
    curl ${CURL_DEFAULT_FLAGS} -fsSLo /tmp/kubectl.sha256 "https://dl.k8s.io/release/${STABLE_VERSION}/bin/linux/${TARGETARCH}/kubectl.sha256" && \
    echo "$(< /tmp/kubectl.sha256)  /usr/local/bin/kubectl" | sha256sum --check && \
    chmod +x /usr/local/bin/kubectl && \
    kubectl version --client && \
    rm /tmp/kubectl.sha256

# OpenTofu installation
# NOTE: When migrating from Terraform 1.8.x, please migrate to OpenTofu 1.8.2 first, then upgrade your OpenTofu installation to the latest version.
# Refs: https://opentofu.org/docs/intro/migration/terraform-1.8/
# https://github.com/opentofu/opentofu/releases
ENV OPENTOFU_VERSION=1.13.9
RUN echo "Installing OpenTofu ${OPENTOFU_VERSION}..." && \
    mkdir -p /tmp/tofu && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sLo /tmp/tofu/tofu.tar.gz https://github.com/opentofu/opentofu/releases/download/v${OPENTOFU_VERSION}/tofu_${OPENTOFU_VERSION}_linux_${TARGETARCH}.tar.gz && \
    tar -C /tmp/tofu -xzf /tmp/tofu/tofu.tar.gz && \
    mv /tmp/tofu/tofu /usr/local/bin/tofu && \
    chmod +x /usr/local/bin/tofu && \
    rm -rf /tmp/tofu

# Terraform and related tools installation.
# Terraform cli
# https://releases.hashicorp.com/terraform/
ENV TERRAFORM_VERSION=1.17.2
RUN echo "Installing Terraform ${TERRAFORM_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} \
    -so /tmp/terraform.zip https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_${TARGETARCH}.zip && \
    unzip /tmp/terraform.zip && \
    mv terraform /usr/local/bin/terraform && \
    chmod +x /usr/local/bin/terraform && \
    rm -f /tmp/terraform.zip

# Terraform Docs
# https://github.com/terraform-docs/terraform-docs/releases
ENV TERRAFORM_DOCS_VERSION=0.25.1
RUN echo "Install Terraform Docs ${TERRAFORM_DOCS_VERSION}..." && \
    mkdir -p /tmp/td && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sLo /tmp/td/terraform-docs.tar.gz https://github.com/terraform-docs/terraform-docs/releases/download/v${TERRAFORM_DOCS_VERSION}/terraform-docs-v${TERRAFORM_DOCS_VERSION}-$(uname)-${TARGETARCH}.tar.gz && \
    tar -C /tmp/td -xzf /tmp/td/terraform-docs.tar.gz && \
    mv /tmp/td/terraform-docs /usr/local/bin/terraform-docs && \
    chmod +x /usr/local/bin/terraform-docs && \
    rm -rf /tmp/td

# Install tflint Terraform Linter
# https://github.com/terraform-linters/tflint/releases
ENV TFLINT_VERSION=0.66.0
RUN echo "Installing tflint Terraform linter ${TFLINT_VERSION}" && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sLo /tmp/tflint.zip https://github.com/terraform-linters/tflint/releases/download/v${TFLINT_VERSION}/tflint_linux_${TARGETARCH}.zip && \
    unzip /tmp/tflint.zip && \
    mv tflint /usr/local/bin/tflint && \
    chmod +x /usr/local/bin/tflint && \
    rm -f /tmp/tflint.zip

# Ktail
# https://github.com/atombender/ktail/releases
ENV KTAIL_VERSION=1.4.0
RUN echo "Installing ktail ${KTAIL_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sL https://github.com/atombender/ktail/releases/download/v${KTAIL_VERSION}/ktail-linux-${TARGETARCH} -o /usr/local/bin/ktail && \
    chmod +x /usr/local/bin/ktail

# kubectx and kubens utilities
# https://github.com/ahmetb/kubectx
ENV KUBECTX_VERSION=0.11.0
RUN curl ${CURL_DEFAULT_FLAGS} \
    -sL https://github.com/ahmetb/kubectx/releases/download/v${KUBECTX_VERSION}/kubectx -o /usr/local/bin/kubectx && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sL https://github.com/ahmetb/kubectx/releases/download/v${KUBECTX_VERSION}/kubens -o /usr/local/bin/kubens && \
    chmod +x /usr/local/bin/kubectx /usr/local/bin/kubens && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sL https://raw.githubusercontent.com/ahmetb/kubectx/v${KUBECTX_VERSION}/completion/kubectx.bash -o /etc/profile.d/kubectx.sh && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sL https://raw.githubusercontent.com/ahmetb/kubectx/v${KUBECTX_VERSION}/completion/kubens.bash -o /etc/profile.d/kubens.sh && \
    chmod +x /etc/profile.d/kubectx.sh /etc/profile.d/kubens.sh

# Kubetail
# https://github.com/johanhaleby/kubetail
ENV KUBETAIL_VERSION=1.6.22
RUN curl ${CURL_DEFAULT_FLAGS} \
    -sL https://raw.githubusercontent.com/johanhaleby/kubetail/${KUBETAIL_VERSION}/kubetail -o /usr/local/bin/kubetail && \
    chmod +x /usr/local/bin/kubetail

# Stern
# https://github.com/stern/stern/releases
ENV STERN_VERSION=1.35.0
RUN echo "Installing stern ${STERN_VERSION}..." && \
    mkdir /tmp/stern && \
    cd /tmp/stern && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sLO https://github.com/stern/stern/releases/download/v${STERN_VERSION}/stern_${STERN_VERSION}_linux_${TARGETARCH}.tar.gz && \
    tar -xvf stern_${STERN_VERSION}_linux_${TARGETARCH}.tar.gz && \
    mv stern /usr/local/bin/stern && \
    rm stern_${STERN_VERSION}_linux_${TARGETARCH}.tar.gz && \
    rm -rf /tmp/stern

# Helm
# https://github.com/helm/helm/releases
ENV HELM_VERSION=3.22.1
RUN echo "Installing helm ${HELM_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sL https://get.helm.sh/helm-v${HELM_VERSION}-linux-${TARGETARCH}.tar.gz -o helm-v${HELM_VERSION}-linux-${TARGETARCH}.tar.gz && \
    tar -xzf helm-v${HELM_VERSION}-linux-${TARGETARCH}.tar.gz && \
    cp linux-${TARGETARCH}/helm /usr/local/bin/helm && \
    rm helm-v${HELM_VERSION}-linux-${TARGETARCH}.tar.gz && \
    rm -fr linux-${TARGETARCH}/

# Helm plugins
# Mapkubeapis https://github.com/helm/helm-mapkubeapis
ENV HELM_PLUGIN_MAPKUBEAPIS_VERSION=v0.6.1
RUN echo "Installing Helm plugin Mapkubeapis ${HELM_PLUGIN_MAPKUBEAPIS_VERSION}..." && \
    helm plugin install --version ${HELM_PLUGIN_MAPKUBEAPIS_VERSION} https://github.com/helm/helm-mapkubeapis

# Velero.
# https://github.com/velero-io/velero/releases
ENV VELERO_VERSION=1.18.4
RUN echo "Installing Velero ${VELERO_VERSION}..." && \
    mkdir -p /velero && \
    cd /velero && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sLO https://github.com/velero-io/velero/releases/download/v${VELERO_VERSION}/velero-v${VELERO_VERSION}-linux-${TARGETARCH}.tar.gz && \
    tar zxvf velero-v${VELERO_VERSION}-linux-${TARGETARCH}.tar.gz && \
    cp velero-v${VELERO_VERSION}-linux-${TARGETARCH}/velero /usr/local/bin/velero && \
    chmod +x /usr/local/bin/velero && \
    rm -rf velero-v${VELERO_VERSION}-linux-${TARGETARCH}.tar.gz

# k9s
# @see https://github.com/derailed/k9s
# https://github.com/derailed/k9s/releases
ENV K9S_VERSION=0.51.0
RUN echo "Installing k9s ${K9S_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sL https://github.com/derailed/k9s/releases/download/v${K9S_VERSION}/k9s_Linux_${TARGETARCH}.tar.gz -o k9s_Linux_${TARGETARCH}.tar.gz && \
    tar -xzf k9s_Linux_${TARGETARCH}.tar.gz && \
    rm k9s_Linux_${TARGETARCH}.tar.gz && \
    mv k9s /usr/local/bin/k9s && \
    chmod +x /usr/local/bin/k9s

# Kube No Trouble - kubent.
# https://github.com/doitintl/kube-no-trouble/releases
ENV KUBENT_VERSION=0.7.3
RUN echo "Installing kubent ${KUBENT_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sfL https://github.com/doitintl/kube-no-trouble/releases/download/${KUBENT_VERSION}/kubent-${KUBENT_VERSION}-linux-${TARGETARCH}.tar.gz | tar -zxO >/usr/local/bin/kubent && \
    chmod +x /usr/local/bin/kubent

# Kubeconform - Kubernetes manifest validator.
# https://github.com/yannh/kubeconform/releases
ENV KUBECONFORM_VERSION=0.8.0
RUN echo "Installing kubeconform ${KUBECONFORM_VERSION}..." && \
    mkdir -p /tmp/kubeconform && \
    cd /tmp/kubeconform && \
    curl ${CURL_DEFAULT_FLAGS} \
    -fsSLO "https://github.com/yannh/kubeconform/releases/download/v${KUBECONFORM_VERSION}/kubeconform-linux-${TARGETARCH}.tar.gz" && \
    curl ${CURL_DEFAULT_FLAGS} \
    -fsSLO "https://github.com/yannh/kubeconform/releases/download/v${KUBECONFORM_VERSION}/CHECKSUMS" && \
    grep " kubeconform-linux-${TARGETARCH}.tar.gz$" CHECKSUMS | sha256sum -c - && \
    tar -xzf "kubeconform-linux-${TARGETARCH}.tar.gz" kubeconform && \
    mv kubeconform /usr/local/bin/kubeconform && \
    chmod +x /usr/local/bin/kubeconform && \
    cd / && \
    rm -rf /tmp/kubeconform && \
    kubeconform -v

# ShellCheck - shell script static analysis.
# https://github.com/koalaman/shellcheck/releases
ENV SHELLCHECK_VERSION=0.11.0
RUN case "${TARGETARCH}" in \
    amd64) SHELLCHECK_ARCH="x86_64" ;; \
    arm64) SHELLCHECK_ARCH="aarch64" ;; \
    *) echo "Unsupported architecture: ${TARGETARCH}" && exit 1 ;; \
    esac && \
    echo "Installing ShellCheck ${SHELLCHECK_VERSION} for arch ${SHELLCHECK_ARCH}..." && \
    mkdir -p /tmp/shellcheck && \
    curl ${CURL_DEFAULT_FLAGS} \
    -fsSL "https://github.com/koalaman/shellcheck/releases/download/v${SHELLCHECK_VERSION}/shellcheck-v${SHELLCHECK_VERSION}.linux.${SHELLCHECK_ARCH}.tar.gz" | tar -xz -C /tmp/shellcheck && \
    mv "/tmp/shellcheck/shellcheck-v${SHELLCHECK_VERSION}/shellcheck" /usr/local/bin/shellcheck && \
    chmod +x /usr/local/bin/shellcheck && \
    rm -rf /tmp/shellcheck && \
    shellcheck --version

# NetBird client - joins a NetBird network from CI, in userspace (netstack) mode.
# https://github.com/netbirdio/netbird/releases
ENV NETBIRD_VERSION=0.84.1
RUN echo "Installing NetBird ${NETBIRD_VERSION}..." && \
    mkdir -p /tmp/netbird && \
    cd /tmp/netbird && \
    curl ${CURL_DEFAULT_FLAGS} \
    -fsSLO "https://github.com/netbirdio/netbird/releases/download/v${NETBIRD_VERSION}/netbird_${NETBIRD_VERSION}_linux_${TARGETARCH}.tar.gz" && \
    curl ${CURL_DEFAULT_FLAGS} \
    -fsSLO "https://github.com/netbirdio/netbird/releases/download/v${NETBIRD_VERSION}/netbird_${NETBIRD_VERSION}_checksums.txt" && \
    grep " netbird_${NETBIRD_VERSION}_linux_${TARGETARCH}.tar.gz$" "netbird_${NETBIRD_VERSION}_checksums.txt" | sha256sum -c - && \
    tar -xzf "netbird_${NETBIRD_VERSION}_linux_${TARGETARCH}.tar.gz" netbird && \
    mv netbird /usr/local/bin/netbird && \
    chmod +x /usr/local/bin/netbird && \
    cd / && \
    rm -rf /tmp/netbird && \
    netbird version

# Cert Manager CLI - cmctl
# https://github.com/cert-manager/cmctl/releases
ENV CMCTL_VERSION=2.6.2
RUN echo "Installing cmctl ${CMCTL_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sfL https://github.com/cert-manager/cmctl/releases/download/v${CMCTL_VERSION}/cmctl_linux_${TARGETARCH} -o /usr/local/bin/cmctl && \
    chmod +x /usr/local/bin/cmctl

# Cloud SQL Auth Proxy
# https://github.com/GoogleCloudPlatform/cloud-sql-proxy/releases
ENV CLOUDSQL_PROXY_VERSION=2.28.0
RUN echo "Install Cloud SQL Auth Proxy version ${CLOUDSQL_PROXY_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sL https://storage.googleapis.com/cloud-sql-connectors/cloud-sql-proxy/v${CLOUDSQL_PROXY_VERSION}/cloud-sql-proxy.linux.${TARGETARCH} -o /usr/local/bin/cloud_sql_proxy && \
    chmod +x /usr/local/bin/cloud_sql_proxy

# Trivy security scanner.
# https://github.com/aquasecurity/trivy/releases
ENV TRIVY_VERSION=0.76.2
RUN echo "Installing Trivy ${TRIVY_VERSION}..." && \
    curl ${CURL_DEFAULT_FLAGS} \
    -sfL https://raw.githubusercontent.com/aquasecurity/trivy/main/contrib/install.sh | sh -s -- v${TRIVY_VERSION} && \
    trivy --version

# Infracost - Terraform cost estimation.
# https://github.com/infracost/infracost/releases
ENV INFRACOST_VERSION=0.10.50
RUN echo "Installing Infracost ${INFRACOST_VERSION}..." && \
    wget ${WGET_DEFAULT_FLAGS} \
    -q "https://github.com/infracost/infracost/releases/download/v${INFRACOST_VERSION}/infracost-linux-${TARGETARCH}.tar.gz" -O /tmp/infracost-linux-${TARGETARCH}.tar.gz && \
    tar -C /tmp -xzf /tmp/infracost-linux-${TARGETARCH}.tar.gz && \
    mv /tmp/infracost-linux-${TARGETARCH} /usr/local/bin/infracost && \
    chmod +x /usr/local/bin/infracost && \
    rm -f /tmp/infracost-linux-${TARGETARCH}.tar.gz

# Install Flux.
# https://github.com/fluxcd/flux2/releases
ENV FLUXCD_VERSION=0.39.0
RUN wget ${WGET_DEFAULT_FLAGS} \
    -q "https://github.com/fluxcd/flux2/releases/download/v${FLUXCD_VERSION}/flux_${FLUXCD_VERSION}_linux_${TARGETARCH}.tar.gz" -O flux_${FLUXCD_VERSION}_linux_${TARGETARCH}.tar.gz && \
    tar -xvf flux_${FLUXCD_VERSION}_linux_${TARGETARCH}.tar.gz && \
    rm flux_${FLUXCD_VERSION}_linux_${TARGETARCH}.tar.gz && \
    mv flux /usr/local/bin/flux && \
    echo "source <(flux completion bash)" >>/etc/profile

# Install Krew - kubectl plugin manager
# https://github.com/kubernetes-sigs/krew/releases
# https://krew.sigs.k8s.io/docs/user-guide/setup/install/
ENV KREW_VERSION=0.5.0
RUN set -x; cd "$(mktemp -d)" && \
    OS="$(uname | tr '[:upper:]' '[:lower:]')" && \
    ARCH="$(uname -m | sed -e 's/x86_64/amd64/' -e 's/\(arm\)\(64\)\?.*/\1\2/' -e 's/aarch64$/arm64/')" && \
    KREW="krew-${OS}_${ARCH}" && \
    curl ${CURL_DEFAULT_FLAGS} \
    -fsSLO "https://github.com/kubernetes-sigs/krew/releases/download/v${KREW_VERSION}/${KREW}.tar.gz" && \
    tar zxvf "${KREW}.tar.gz" && \
    rm "${KREW}.tar.gz" && \
    ./"${KREW}" install krew

ENV PATH="/root/.krew/bin:$PATH"

# Install kube-capacity using krew https://github.com/robscott/kube-capacity
RUN kubectl krew install resource-capacity && \
    # Install community-images using krew https://github.com/kubernetes-sigs/community-images#kubectl-community-images
    kubectl krew install community-images

# Install pluto
# https://github.com/FairwindsOps/pluto/releases
ENV PLUTO_VERSION=5.24.5
RUN wget ${WGET_DEFAULT_FLAGS} \
    -q "https://github.com/FairwindsOps/pluto/releases/download/v${PLUTO_VERSION}/pluto_${PLUTO_VERSION}_linux_${TARGETARCH}.tar.gz" -O pluto_${PLUTO_VERSION}_linux_${TARGETARCH}.tar.gz && \
    tar -xvf pluto_${PLUTO_VERSION}_linux_${TARGETARCH}.tar.gz && \
    rm pluto_${PLUTO_VERSION}_linux_${TARGETARCH}.tar.gz && \
    chmod +x pluto && \
    mv pluto /usr/local/bin/pluto

# Install Sveltosctl
# https://github.com/projectsveltos/sveltosctl/releases
ENV SVELTOSCTL_VERSION=1.17.0
RUN wget ${WGET_DEFAULT_FLAGS} \
    -q "https://github.com/projectsveltos/sveltosctl/releases/download/v${SVELTOSCTL_VERSION}/sveltosctl-linux-${TARGETARCH}" -O sveltosctl && \
    chmod +x sveltosctl && \
    mv sveltosctl /usr/local/bin/sveltosctl

# Install Kyverno CLI
# https://github.com/kyverno/kyverno/releases
ENV KYVERNOCTL_VERSION=1.20.0
RUN case "${TARGETARCH}" in \
    amd64) KYVERNO_ARCH="x86_64" ;; \
    arm64) KYVERNO_ARCH="arm64" ;; \
    *) echo "Unsupported architecture: ${TARGETARCH}" && exit 1 ;; \
    esac && \
    echo "Installing Kyverno CLI version ${KYVERNOCTL_VERSION} for arch ${KYVERNO_ARCH}" && \
    wget ${WGET_DEFAULT_FLAGS} \
    -q "https://github.com/kyverno/kyverno/releases/download/v${KYVERNOCTL_VERSION}/kyverno-cli_v${KYVERNOCTL_VERSION}_linux_${KYVERNO_ARCH}.tar.gz" -O /tmp/kyverno-cli-linux-${KYVERNO_ARCH}.tar.gz && \
    tar -xzf /tmp/kyverno-cli-linux-${KYVERNO_ARCH}.tar.gz -C /tmp && \
    mv /tmp/kyverno /usr/local/bin/kyverno && \
    chmod +x /usr/local/bin/kyverno && \
    rm -f /tmp/kyverno-cli-linux-${KYVERNO_ARCH}.tar.gz

# Install Aliyun CLI
# https://www.alibabacloud.com/help/en/cli/install-cli-on-linux
RUN wget ${WGET_DEFAULT_FLAGS} \
    -q "https://aliyuncli.alicdn.com/aliyun-cli-linux-latest-${TARGETARCH}.tgz" -O /tmp/aliyun-cli-linux-latest-${TARGETARCH}.tgz && \
    tar -xzf /tmp/aliyun-cli-linux-latest-${TARGETARCH}.tgz -C /tmp && \
    test -f /tmp/aliyun && \
    mv /tmp/aliyun /usr/local/bin/aliyun && \
    chmod +x /usr/local/bin/aliyun && \
    rm -rf /tmp/aliyun-cli-linux-latest-${TARGETARCH}.tgz

# Install GitHub CLI
# https://github.com/cli/cli/releases
ENV GH_CLI_VERSION=2.105.0
RUN wget ${WGET_DEFAULT_FLAGS} \
    -q "https://github.com/cli/cli/releases/download/v${GH_CLI_VERSION}/gh_${GH_CLI_VERSION}_linux_${TARGETARCH}.tar.gz" -O /tmp/gh_${GH_CLI_VERSION}_linux_${TARGETARCH}.tar.gz && \
    tar -xzf /tmp/gh_${GH_CLI_VERSION}_linux_${TARGETARCH}.tar.gz -C /tmp && \
    test -f /tmp/gh_${GH_CLI_VERSION}_linux_${TARGETARCH}/bin/gh && \
    mv /tmp/gh_${GH_CLI_VERSION}_linux_${TARGETARCH}/bin/gh /usr/local/bin/gh && \
    chmod +x /usr/local/bin/gh && \
    rm -rf /tmp/gh_${GH_CLI_VERSION}_linux_${TARGETARCH}.tar.gz && \
    rm -rf /tmp/gh_${GH_CLI_VERSION}_linux_${TARGETARCH}/

# Copy alias functions
COPY bash_functions.sh /etc/profile.d/bash_functions.sh
RUN chmod +x /etc/profile.d/bash_functions.sh

RUN echo "PS1='\[\033[1;36m\]\u\[\033[1;31m\]@\[\033[1;32m\]\h:\[\033[1;35m\]\w\[\033[1;31m\]\$\[\033[0m\] '" >>/etc/profile && \
    echo "if [ -f /etc/profile.d/bash_completion.sh ]; then source /etc/profile.d/bash_completion.sh; fi" >>/etc/profile && \
    echo "export PATH=/google-cloud-sdk/bin:/root/.krew/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" >>/etc/profile && \
    echo "export TERM=xterm" >>/etc/profile && \
    echo "alias k=\"kubectl\"" >>/etc/profile && \
    echo "alias events=\"kubectl get events --all-namespaces --sort-by=.metadata.creationTimestamp\"" >>/etc/profile && \
    echo "alias watch-events=\"kubectl get events -w --all-namespaces\"" >>/etc/profile && \
    echo "alias nodes=\"kubectl get nodes\"" >>/etc/profile && \
    echo "alias top-nodes=\"kubectl top nodes\"" >>/etc/profile && \
    echo "alias pods=\"kubectl get pod --all-namespaces\"" >>/etc/profile && \
    echo "alias deployments=\"kubectl get deployments --all-namespaces\"" >>/etc/profile && \
    echo "alias jobs=\"kubectl get jobs --all-namespaces\"" >>/etc/profile && \
    echo "alias cronjobs=\"kubectl get cronjobs --all-namespaces\"" >>/etc/profile && \
    echo "alias ingress=\"kubectl get ingress --all-namespaces\"" >>/etc/profile && \
    echo "alias services=\"kubectl get services --all-namespaces\"" >>/etc/profile && \
    echo "alias kdp-error=\"kubectl get pods | grep Error | cut -d' ' -f 1 | xargs kubectl delete pod\"" >>/etc/profile && \
    echo "alias kdp-evicted=\"kubectl get pods | grep Evicted | cut -d' ' -f 1 | xargs kubectl delete pod\"" >>/etc/profile && \
    echo "alias helm3=\"helm\"" >>/etc/profile && \
    echo "alias kube-capacity=\"kubectl resource-capacity\"" >>/etc/profile && \
    echo "alias grep=\"grep --color=auto\"" >>/etc/profile && \
    echo "source <(kubectl completion bash)" >>/etc/profile && \
    echo "complete -o default -F __start_kubectl k" >>/etc/profile && \
    echo "source <(helm completion bash)" >>/etc/profile && \
    echo "source <(cmctl completion bash)" >>/etc/profile && \
    echo "source <(velero completion bash)" >>/etc/profile && \
    echo "source <(pluto completion bash)" >>/etc/profile && \
    echo "source <(kyverno completion bash)" >>/etc/profile && \
    echo "source <(gh completion -s bash)" >>/etc/profile

# Set bash as default shell
CMD [ "/bin/bash" ]
