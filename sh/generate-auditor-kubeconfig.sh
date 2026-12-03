#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Script: generate-auditor-kubeconfig.sh
# Deskripsi: Otomasi pembuatan sertifikat X.509 K8s client untuk auditor keamanan /
#            AI Analyst, pembuatan ClusterRoleBinding ke ClusterRole cluster-auditor,
#            dan pengemasan file kubeconfig mandiri (Read-Only cluster-wide tanpa secrets/exec).
# ==============================================================================

if [ $# -lt 1 ]; then
  echo "Penggunaan: $0 <AUDITOR_USER> [OUTPUT_DIR]"
  echo "Contoh:     $0 auditor-security"
  echo "Contoh:     $0 internal-audit ./certs"
  exit 1
fi

USER_NAME="$1"
OUTPUT_DIR="${2:-.}"
ROLE_NAME="cluster-auditor"
EXPIRATION_SECONDS=31536000 # 365 Hari (1 Tahun)

mkdir -p "${OUTPUT_DIR}"
WORK_DIR=$(mktemp -d)
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "========================================================================"
echo "🕵️ SETUP CLUSTER AUDITOR UNTUK: ${USER_NAME}"
echo "========================================================================"

echo "==> 1. Memeriksa ketersediaan ClusterRole '${ROLE_NAME}'..."
if ! kubectl get clusterrole "${ROLE_NAME}" >/dev/null 2>&1; then
  echo "[INFO] ClusterRole '${ROLE_NAME}' belum terpasang. Menerapkan dari cluster-auditor-role.yaml..."
  YAML_PATH="$(dirname "$0")/../yaml/cluster-auditor-role.yaml"
  if [ ! -f "${YAML_PATH}" ]; then
    YAML_PATH="$(dirname "$0")/cluster-auditor-role.yaml"
  fi
  kubectl apply -f "${YAML_PATH}"
fi

echo "==> 2. Membuat private key dan Certificate Signing Request (CSR)..."
openssl genrsa -out "${WORK_DIR}/${USER_NAME}.key" 2048
openssl req -new -key "${WORK_DIR}/${USER_NAME}.key" \
  -out "${WORK_DIR}/${USER_NAME}.csr" \
  -subj "/CN=${USER_NAME}/O=security-auditors"

CSR_BASE64=$(base64 -w 0 "${WORK_DIR}/${USER_NAME}.csr")

kubectl delete csr "${USER_NAME}-csr" 2>/dev/null || true

echo "==> 3. Mendaftarkan CSR ke Kubernetes API (Masa aktif: 1 tahun)..."
cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${USER_NAME}-csr
  labels:
    rbac.internal/managed: "true"
    rbac.internal/category: "auditor"
spec:
  request: ${CSR_BASE64}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: ${EXPIRATION_SECONDS}
  usages:
  - client auth
EOF

echo "==> 4. Meng-approve CSR di Kubernetes..."
kubectl certificate approve "${USER_NAME}-csr"

echo "==> 5. Menunggu dan mengunduh sertifikat CRT yang telah disetujui..."
CERT_DATA=""
for _ in $(seq 1 20); do
  CERT_DATA=$(kubectl get csr "${USER_NAME}-csr" -o jsonpath='{.status.certificate}' || true)
  if [ -n "${CERT_DATA}" ]; then
    break
  fi
  sleep 0.5
done
if [ -z "${CERT_DATA}" ]; then
  echo "[ERROR] Sertifikat untuk CSR '${USER_NAME}-csr' belum diterbitkan setelah 10 detik."
  exit 1
fi
echo "${CERT_DATA}" | base64 -d > "${WORK_DIR}/${USER_NAME}.crt"

echo "==> 6. Mengikat user '${USER_NAME}' ke ClusterRole '${ROLE_NAME}'..."
cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: cluster-auditor-${USER_NAME}
  labels:
    app.kubernetes.io/name: cluster-auditor
    app.kubernetes.io/part-of: rbac-governance
    app.kubernetes.io/managed-by: rbac-script
    rbac.internal/managed: "true"
    rbac.internal/category: "auditor"
subjects:
- kind: User
  name: ${USER_NAME}
  apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: ${ROLE_NAME}
  apiGroup: rbac.authorization.k8s.io
EOF

echo "==> 7. Mengemas file kubeconfig mandiri (standalone)..."
CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

KUBECONFIG_FILE="${OUTPUT_DIR}/${USER_NAME}-kubeconfig.yaml"

kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-cluster "${CLUSTER_NAME}" \
  --server="${CLUSTER_SERVER}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set "clusters.${CLUSTER_NAME}.certificate-authority-data" "${CLUSTER_CA}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-credentials "${USER_NAME}" \
  --client-certificate="${WORK_DIR}/${USER_NAME}.crt" \
  --client-key="${WORK_DIR}/${USER_NAME}.key" \
  --embed-certs=true
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-context "${USER_NAME}-context" \
  --cluster="${CLUSTER_NAME}" \
  --user="${USER_NAME}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" use-context "${USER_NAME}-context"

chmod 600 "${KUBECONFIG_FILE}"

echo ""
echo "========================================================================"
echo "✅ Kubeconfig Auditor berhasil dibuat di: ${KUBECONFIG_FILE}"
echo "========================================================================"
echo ""
echo "==> 8. Verifikasi hak audit & batas keamanan:"
echo "--- Hak Audit Cluster-Wide (Harus bernilai YES) ---"
echo -n "• Read pods (all namespaces):        "
kubectl auth can-i --as="${USER_NAME}" get pods -A || true
echo -n "• Read nodes:                        "
kubectl auth can-i --as="${USER_NAME}" get nodes -A || true
echo -n "• Read roles:                        "
kubectl auth can-i --as="${USER_NAME}" get roles -A || true
echo -n "• Read clusterroles:                 "
kubectl auth can-i --as="${USER_NAME}" get clusterroles -A || true
echo -n "• Read validatingadmissionpolicies:  "
kubectl auth can-i --as="${USER_NAME}" get validatingadmissionpolicies -A || true
echo -n "• Read pod logs:                     "
kubectl auth can-i --as="${USER_NAME}" get pods --subresource=log -n kube-system || true

echo ""
echo "--- Batasan Keamanan (Harus bernilai NO) ---"
echo -n "• Read secrets (all namespaces):     "
kubectl auth can-i --as="${USER_NAME}" get secrets -A || true
echo -n "• Exec container:                    "
kubectl auth can-i --as="${USER_NAME}" create pods --subresource=exec -n default || true
echo -n "• Create/Modify workloads:           "
kubectl auth can-i --as="${USER_NAME}" create deployments -n default || true
echo -n "• Delete nodes:                      "
kubectl auth can-i --as="${USER_NAME}" delete nodes -A || true
echo -n "• Modify RBAC:                       "
kubectl auth can-i --as="${USER_NAME}" create clusterrolebindings -A || true
echo "========================================================================"
