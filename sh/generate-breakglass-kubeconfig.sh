#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Script: generate-breakglass-kubeconfig.sh
# Deskripsi: Otomasi pembuatan kredensial darurat (Break-Glass Admin)
#            menggunakan sertifikat X.509 K8s client (CN=breakglass-admin/O=breakglass-admins),
#            binding ke ClusterRole cluster-admin, dan pengemasan file kubeconfig mandiri.
# ==============================================================================

OUTPUT_DIR="${1:-./certs}"
USER_NAME="breakglass-admin"
GROUP_NAME="breakglass-admins"
CSR_NAME="breakglass-admin-csr"
EXPIRATION_SECONDS=31536000 # 365 Hari (1 Tahun)

mkdir -p "${OUTPUT_DIR}"
WORK_DIR=$(mktemp -d)
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "========================================================================"
echo "🚨 MEMBUAT KREDENSIAL BREAK-GLASS (EMERGENCY ONLY)"
echo "========================================================================"

echo "==> 1. Membuat private key dan Certificate Signing Request (CSR)..."
openssl genrsa -out "${WORK_DIR}/${USER_NAME}.key" 2048
openssl req -new -key "${WORK_DIR}/${USER_NAME}.key" \
  -out "${WORK_DIR}/${USER_NAME}.csr" \
  -subj "/CN=${USER_NAME}/O=${GROUP_NAME}"

CSR_BASE64=$(base64 -w 0 "${WORK_DIR}/${USER_NAME}.csr")

# Hapus CSR lama jika masih ada
kubectl delete csr "${CSR_NAME}" 2>/dev/null || true

echo "==> 2. Mendaftarkan CSR ke Kubernetes API (Validitas: 1 Tahun)..."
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

echo "==> 3. Meng-approve CSR di Kubernetes..."
kubectl certificate approve "${CSR_NAME}"

echo "==> 4. Menunggu dan mengunduh sertifikat CRT yang telah ditandatangani..."
CERT_DATA=""
for _ in $(seq 1 20); do
  CERT_DATA=$(kubectl get csr "${CSR_NAME}" -o jsonpath='{.status.certificate}' || true)
  if [ -n "${CERT_DATA}" ]; then
    break
  fi
  sleep 0.5
done
if [ -z "${CERT_DATA}" ]; then
  echo "[ERROR] Sertifikat untuk CSR '${CSR_NAME}' belum diterbitkan setelah 10 detik."
  exit 1
fi
echo "${CERT_DATA}" | base64 -d > "${WORK_DIR}/${USER_NAME}.crt"

echo "==> 5. Menerapkan ClusterRoleBinding ke ClusterRole 'cluster-admin'..."
YAML_PATH="$(dirname "$0")/../yaml/breakglass-admin-binding.yaml"
if [ ! -f "${YAML_PATH}" ]; then
  YAML_PATH="$(dirname "$0")/breakglass-admin-binding.yaml"
fi
kubectl apply -f "${YAML_PATH}"

echo "==> 6. Mengemas file kubeconfig mandiri (standalone)..."
CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

KUBECONFIG_FILE="${OUTPUT_DIR}/breakglass-kubeconfig.yaml"

kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-cluster "${CLUSTER_NAME}" \
  --server="${CLUSTER_SERVER}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set "clusters.${CLUSTER_NAME}.certificate-authority-data" "${CLUSTER_CA}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-credentials "${USER_NAME}" \
  --client-certificate="${WORK_DIR}/${USER_NAME}.crt" \
  --client-key="${WORK_DIR}/${USER_NAME}.key" \
  --embed-certs=true
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-context breakglass-context \
  --cluster="${CLUSTER_NAME}" \
  --user="${USER_NAME}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" use-context breakglass-context

chmod 600 "${KUBECONFIG_FILE}"

echo ""
echo "========================================================================"
echo "✅ Kubeconfig Break-Glass berhasil dibuat di: ${KUBECONFIG_FILE}"
echo "⚠️  PERINGATAN: Simpan file ini di brankas offline / password manager terenkripsi!"
echo "========================================================================"
echo ""
echo "==> 7. Menguji verifikasi akses (kubectl get nodes):"
kubectl --kubeconfig="${KUBECONFIG_FILE}" get nodes
echo "========================================================================"
