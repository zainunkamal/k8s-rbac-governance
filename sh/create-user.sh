#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Script: create-user.sh
# Deskripsi: Script satu pintu yang mudah digunakan untuk membuat kredensial user
#            (X.509 Kubeconfig) bagi:
#            1. platform-operator (SRE / Admin Kluster Harian)
#            2. cluster-auditor   (Audit Keamanan & Monitoring Read-Only)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
YAML_DIR="${SCRIPT_DIR}/../yaml"

show_header() {
  echo "========================================================================"
  echo " 🔐 KUBERNETES RBAC ACCESS GENERATOR"
  echo "========================================================================"
}

show_usage() {
  echo "Penggunaan (Mode Cepat):"
  echo "  $0 <role> <username> [output_dir]"
  echo ""
  echo "Pilihan Role:"
  echo "  • operator / platform-operator : SRE / Admin Kluster Harian (tanpa secrets/exec)"
  echo "  • auditor / cluster-auditor    : Security & Monitoring Read-Only (tanpa secrets/exec)"
  echo ""
  echo "Contoh:"
  echo "  $0 operator <USER>"
  echo "  $0 auditor inspector-keamanan ./certs"
  echo ""
  echo "Atau jalankan tanpa argumen untuk Mode Interaktif:"
  echo "  $0"
  echo "========================================================================"
}

# --- 1. Parsing Argumen atau Mode Interaktif ---
if [ $# -ge 2 ]; then
  INPUT_ROLE="$1"
  USER_NAME="$2"
  OUTPUT_DIR="${3:-./certs}"
elif [ $# -eq 0 ]; then
  show_header
  echo "Pilih Profil Akses yang ingin dibuat:"
  echo "  1) platform-operator (SRE / Admin Kluster Harian - kelola pod/node/pv, tanpa secrets/exec)"
  echo "  2) cluster-auditor   (Audit & Monitoring - baca seluruh resource, tanpa secrets/exec)"
  echo ""
  read -rp "Masukkan pilihan [1 atau 2]: " CHOICE
  case "${CHOICE}" in
    1) INPUT_ROLE="platform-operator" ;;
    2) INPUT_ROLE="cluster-auditor" ;;
    *) echo "[ERROR] Pilihan tidak valid!"; exit 1 ;;
  esac

  echo ""
  read -rp "Masukkan Nama User (contoh: sre-admin, budi, security-tim): " USER_NAME
  if [ -z "${USER_NAME}" ]; then
    echo "[ERROR] Nama user tidak boleh kosong!"; exit 1
  fi

  read -rp "Masukkan Direktori Output [default: ./certs]: " CUSTOM_OUT
  OUTPUT_DIR="${CUSTOM_OUT:-./certs}"
else
  show_usage
  exit 1
fi

# --- 2. Normalisasi Role & Konfigurasi ---
case "${INPUT_ROLE}" in
  operator|platform-operator|sre)
    ROLE_NAME="platform-operator"
    ROLE_FILE="${YAML_DIR}/platform-operator-role.yaml"
    EXPIRATION_SECONDS=31536000 # 365 Hari (1 Tahun)
    EXPIRATION_TEXT="1 Tahun (365 Hari)"
    GROUP_NAME="platform-operators"
    ROLE_CATEGORY="human"
    ;;
  auditor|cluster-auditor|audit)
    ROLE_NAME="cluster-auditor"
    ROLE_FILE="${YAML_DIR}/cluster-auditor-role.yaml"
    EXPIRATION_SECONDS=31536000 # 365 Hari (1 Tahun)
    EXPIRATION_TEXT="1 Tahun (365 Hari)"
    GROUP_NAME="security-auditors"
    ROLE_CATEGORY="auditor"
    ;;
  *)
    echo "[ERROR] Role '${INPUT_ROLE}' tidak dikenal!"
    echo "Pilihan yang tersedia: platform-operator (operator) atau cluster-auditor (auditor)"
    exit 1
    ;;
esac

mkdir -p "${OUTPUT_DIR}"
WORK_DIR=$(mktemp -d)
trap 'rm -rf "${WORK_DIR}"' EXIT

echo ""
show_header
echo "👤 Target User       : ${USER_NAME}"
echo "🛡️  Profil Akses     : ${ROLE_NAME}"
echo "⏳ Masa Berlaku     : ${EXPIRATION_TEXT}"
echo "📁 Konfigurasi Role : ${ROLE_FILE}"
echo "💾 Direktori Output : ${OUTPUT_DIR}"
echo "========================================================================"

# --- 3. Memastikan ClusterRole Terpasang di Kluster ---
echo "==> 1. Memeriksa ketersediaan ClusterRole '${ROLE_NAME}' di kluster..."
if ! kubectl get clusterrole "${ROLE_NAME}" >/dev/null 2>&1; then
  echo "       [INFO] ClusterRole '${ROLE_NAME}' belum ada di kluster."
  echo "       Menerapkan manifest: ${ROLE_FILE}..."
  kubectl apply -f "${ROLE_FILE}"
else
  echo "       [OK] ClusterRole '${ROLE_NAME}' sudah aktif."
fi

# --- 4. Generate Private Key & CSR ---
echo "==> 2. Menghasilkan Private Key dan Certificate Signing Request (CSR)..."
openssl genrsa -out "${WORK_DIR}/${USER_NAME}.key" 2048
openssl req -new -key "${WORK_DIR}/${USER_NAME}.key" \
  -out "${WORK_DIR}/${USER_NAME}.csr" \
  -subj "/CN=${USER_NAME}/O=${GROUP_NAME}"

CSR_BASE64=$(base64 -w 0 "${WORK_DIR}/${USER_NAME}.csr")
CSR_NAME="${USER_NAME}-${ROLE_NAME}-csr"

kubectl delete csr "${CSR_NAME}" 2>/dev/null || true

# --- 5. Submit & Approve CSR di K8s ---
echo "==> 3. Mendaftarkan CSR ke Kubernetes API Server..."
cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${CSR_NAME}
  labels:
    rbac.internal/managed: "true"
    rbac.internal/category: "${ROLE_CATEGORY}"
spec:
  request: ${CSR_BASE64}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: ${EXPIRATION_SECONDS}
  usages:
  - client auth
EOF

echo "==> 4. Meng-approve CSR di Kubernetes..."
kubectl certificate approve "${CSR_NAME}"

echo "==> 5. Menunggu dan mengunduh sertifikat CRT yang telah ditandatangani oleh CA kluster..."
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

# --- 6. Mengikat User ke Role via ClusterRoleBinding ---
BINDING_NAME="${ROLE_NAME}-${USER_NAME}"
echo "==> 6. Membuat/memperbarui ClusterRoleBinding: '${BINDING_NAME}'..."
cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: ${BINDING_NAME}
  labels:
    app.kubernetes.io/name: ${ROLE_NAME}
    app.kubernetes.io/part-of: rbac-governance
    app.kubernetes.io/managed-by: create-user-script
    rbac.internal/managed: "true"
    rbac.internal/category: "${ROLE_CATEGORY}"
subjects:
- kind: User
  name: ${USER_NAME}
  apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: ${ROLE_NAME}
  apiGroup: rbac.authorization.k8s.io
EOF

# --- 7. Mengemas File Kubeconfig Mandiri (Standalone) ---
echo "==> 7. Mengemas file kubeconfig mandiri..."
CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

KUBECONFIG_FILE="${OUTPUT_DIR}/${USER_NAME}-${ROLE_NAME}-kubeconfig.yaml"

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

# --- 8. Ringkasan Informasi Konfigurasi ---
echo ""
echo "========================================================================"
echo "🎉 KUBECONFIG BERHASIL DIBUAT!"
echo "========================================================================"
echo "📍 POSISI KONFIGURASI:"
echo "   1. File Manifest Definisi Hak Akses:"
echo "      ↳ ${ROLE_FILE}"
echo "   2. Objek Binding di Kluster Kubernetes:"
echo "      ↳ ClusterRoleBinding: ${BINDING_NAME}"
echo "        (Cek dengan: kubectl get clusterrolebinding ${BINDING_NAME})"
echo "   3. File Kubeconfig Klien:"
echo "      ↳ ${KUBECONFIG_FILE}"
echo ""
echo "🚀 CARA PENGGUNAAN OLEH USER:"
echo "   • Cara Langsung:"
echo "     kubectl --kubeconfig=${KUBECONFIG_FILE} get nodes"
echo "   • Atau set environment variable:"
echo "     export KUBECONFIG=$(realpath "${KUBECONFIG_FILE}")"
echo "     kubectl get pods -A"
echo "========================================================================"

# --- 9. Pengujian & Verifikasi Izin Otomatis ---
echo ""
echo "==> 8. Verifikasi Otomatis Hak Akses User '${USER_NAME}':"

if [ "${ROLE_NAME}" = "platform-operator" ]; then
  echo "--- Hak Operasional SRE (Harus bernilai YES) ---"
  echo -n "• Cordon/Patch nodes:     "
  kubectl auth can-i --as="${USER_NAME}" patch nodes -A || true
  echo -n "• Drain/Evict pods:       "
  kubectl auth can-i --as="${USER_NAME}" create pods --subresource=eviction -n default || true
  echo -n "• Delete pods:            "
  kubectl auth can-i --as="${USER_NAME}" delete pods -n default || true
  echo -n "• Manage deployments:     "
  kubectl auth can-i --as="${USER_NAME}" create deployments -n default || true

  echo ""
  echo "--- Batasan Kritis (Harus bernilai NO) ---"
  echo -n "• Baca secrets:           "
  kubectl auth can-i --as="${USER_NAME}" get secrets -A || true
  echo -n "• Exec ke container:      "
  kubectl auth can-i --as="${USER_NAME}" create pods --subresource=exec -n default || true
  echo -n "• Hapus namespace:        "
  kubectl auth can-i --as="${USER_NAME}" delete namespaces -A || true
  echo -n "• Hapus node:             "
  kubectl auth can-i --as="${USER_NAME}" delete nodes -A || true
  echo -n "• Ubah RBAC:              "
  kubectl auth can-i --as="${USER_NAME}" create clusterrolebindings -A || true
elif [ "${ROLE_NAME}" = "cluster-auditor" ]; then
  echo "--- Hak Audit Kluster (Harus bernilai YES) ---"
  echo -n "• Baca pods (semua ns):   "
  kubectl auth can-i --as="${USER_NAME}" get pods -A || true
  echo -n "• Baca nodes:             "
  kubectl auth can-i --as="${USER_NAME}" get nodes -A || true
  echo -n "• Baca roles:             "
  kubectl auth can-i --as="${USER_NAME}" get roles -A || true
  echo -n "• Baca clusterroles:      "
  kubectl auth can-i --as="${USER_NAME}" get clusterroles -A || true
  echo -n "• Baca log pod:           "
  kubectl auth can-i --as="${USER_NAME}" get pods --subresource=log -n kube-system || true

  echo ""
  echo "--- Batasan Kritis (Harus bernilai NO) ---"
  echo -n "• Baca secrets:           "
  kubectl auth can-i --as="${USER_NAME}" get secrets -A || true
  echo -n "• Exec container:         "
  kubectl auth can-i --as="${USER_NAME}" create pods --subresource=exec -n default || true
  echo -n "• Buat workload:          "
  kubectl auth can-i --as="${USER_NAME}" create deployments -n default || true
  echo -n "• Hapus apapun:           "
  kubectl auth can-i --as="${USER_NAME}" delete pods -n default || true
fi

echo "========================================================================"
