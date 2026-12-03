#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Script: generate-namespace-admin-kubeconfig.sh
# Deskripsi: Otomasi penyiapan namespace terlindungi Pod Security Admission (PSA),
#            pembuatan sertifikat X.509 pemilik aplikasi (CN=<USERNAME>),
#            binding ke ClusterRole bawaan 'admin' di namespace target,
#            dan pengemasan kubeconfig dengan default namespace terkunci.
# ==============================================================================

if [ $# -lt 2 ]; then
  echo "Penggunaan: $0 <USERNAME> <TARGET_NS> [OUTPUT_DIR]"
  echo "Contoh:     $0 budi app-finance"
  echo "Contoh:     $0 tech-lead app-portal ./certs"
  exit 1
fi

USER_NAME="$1"
TARGET_NS="$2"
OUTPUT_DIR="${3:-.}"
CSR_NAME="${USER_NAME}-${TARGET_NS}-csr"
EXPIRATION_SECONDS=7776000 # 90 Hari

mkdir -p "${OUTPUT_DIR}"
WORK_DIR=$(mktemp -d)
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "========================================================================"
echo "🏢 SETUP NAMESPACE-ADMIN UNTUK: ${USER_NAME} (NAMESPACE: ${TARGET_NS})"
echo "========================================================================"

echo "==> 1. Memastikan namespace '${TARGET_NS}' ada dan menerapkan Pod Security Admission (PSA)..."
kubectl create namespace "${TARGET_NS}" --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace "${TARGET_NS}" \
  pod-security.kubernetes.io/enforce=baseline \
  pod-security.kubernetes.io/warn=restricted \
  --overwrite

echo "==> 2. Membuat private key dan Certificate Signing Request (CSR)..."
openssl genrsa -out "${WORK_DIR}/${USER_NAME}.key" 2048
openssl req -new -key "${WORK_DIR}/${USER_NAME}.key" \
  -out "${WORK_DIR}/${USER_NAME}.csr" \
  -subj "/CN=${USER_NAME}"

CSR_BASE64=$(base64 -w 0 "${WORK_DIR}/${USER_NAME}.csr")

kubectl delete csr "${CSR_NAME}" 2>/dev/null || true

echo "==> 3. Mendaftarkan CSR ke Kubernetes API..."
cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${CSR_NAME}
  labels:
    rbac.internal/managed: "true"
    rbac.internal/category: "human"
spec:
  request: ${CSR_BASE64}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: ${EXPIRATION_SECONDS}
  usages:
  - client auth
EOF

echo "==> 4. Meng-approve CSR di Kubernetes..."
kubectl certificate approve "${CSR_NAME}"

echo "==> 5. Mengunduh sertifikat CRT yang telah ditandatangani..."
kubectl get csr "${CSR_NAME}" -o jsonpath='{.status.certificate}' | base64 -d > "${WORK_DIR}/${USER_NAME}.crt"

echo "==> 6. Mengikat user '${USER_NAME}' ke ClusterRole bawaan 'admin' di namespace '${TARGET_NS}'..."
cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ns-admin-${USER_NAME}
  namespace: ${TARGET_NS}
  labels:
    app.kubernetes.io/name: namespace-admin
    app.kubernetes.io/part-of: rbac-governance
    app.kubernetes.io/managed-by: rbac-script
    rbac.internal/managed: "true"
    rbac.internal/category: "human"
subjects:
- kind: User
  name: ${USER_NAME}
  apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: admin
  apiGroup: rbac.authorization.k8s.io
EOF

echo "==> 7. Mengemas file kubeconfig dengan default namespace '${TARGET_NS}' terkunci..."
CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

KUBECONFIG_FILE="${OUTPUT_DIR}/${USER_NAME}-${TARGET_NS}-kubeconfig.yaml"

kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-cluster "${CLUSTER_NAME}" \
  --server="${CLUSTER_SERVER}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set "clusters.${CLUSTER_NAME}.certificate-authority-data" "${CLUSTER_CA}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-credentials "${USER_NAME}" \
  --client-certificate="${WORK_DIR}/${USER_NAME}.crt" \
  --client-key="${WORK_DIR}/${USER_NAME}.key" \
  --embed-certs=true
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-context "${USER_NAME}-context" \
  --cluster="${CLUSTER_NAME}" \
  --user="${USER_NAME}" \
  --namespace="${TARGET_NS}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" use-context "${USER_NAME}-context"

chmod 600 "${KUBECONFIG_FILE}"

echo ""
echo "========================================================================"
echo "✅ Kubeconfig berhasil dibuat di: ${KUBECONFIG_FILE}"
echo "========================================================================"
echo ""
echo "==> 8. Verifikasi hak operasional & isolasi namespace:"
echo "--- Hak Operasional di '${TARGET_NS}' (Harus bernilai YES) ---"
echo -n "• Create deployments:     "
kubectl auth can-i --as="${USER_NAME}" create deployments -n "${TARGET_NS}" || true
echo -n "• Get secrets:            "
kubectl auth can-i --as="${USER_NAME}" get secrets -n "${TARGET_NS}" || true
echo -n "• Create rolebindings:    "
kubectl auth can-i --as="${USER_NAME}" create rolebindings -n "${TARGET_NS}" || true
echo -n "• Get resourcequotas:     "
kubectl auth can-i --as="${USER_NAME}" get resourcequotas -n "${TARGET_NS}" || true

echo ""
echo "--- Batasan Keamanan & Isolasi (Harus bernilai NO) ---"
echo -n "• Update resourcequotas:  "
kubectl auth can-i --as="${USER_NAME}" update resourcequotas -n "${TARGET_NS}" || true
echo -n "• Delete namespaces:      "
kubectl auth can-i --as="${USER_NAME}" delete namespaces || true
echo -n "• Access kube-system:     "
kubectl auth can-i --as="${USER_NAME}" get pods -n kube-system || true
echo -n "• Get nodes:              "
kubectl auth can-i --as="${USER_NAME}" get nodes || true
echo "========================================================================"
