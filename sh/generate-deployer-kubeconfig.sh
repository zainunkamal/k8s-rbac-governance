#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Script: generate-deployer-kubeconfig.sh
# Deskripsi: Otomasi pembuatan ServiceAccount & Token untuk CI/CD (GitOps Deployer),
#            mengikatnya ke ClusterRole 'gitops-deployer' hanya di namespace target
#            melalui RoleBinding, dan mengemas file kubeconfig mandiri.
# ==============================================================================

if [ $# -lt 2 ]; then
  echo "Penggunaan: $0 <APP_NAME> <TARGET_NS> [OUTPUT_DIR]"
  echo "Contoh:     $0 portal app-portal"
  echo "Contoh:     $0 backend-api finance-prod ./certs"
  exit 1
fi

APP_NAME="$1"
TARGET_NS="$2"
OUTPUT_DIR="${3:-.}"
SA_NAME="deployer-${APP_NAME}"
ROLE_NAME="gitops-deployer"
TOKEN_DURATION="720h" # 30 Hari

mkdir -p "${OUTPUT_DIR}"

echo "========================================================================"
echo "🚀 SETUP GITOPS/CICD DEPLOYER: ${SA_NAME} (NAMESPACE: ${TARGET_NS})"
echo "========================================================================"

echo "==> 1. Memeriksa ketersediaan ClusterRole '${ROLE_NAME}'..."
if ! kubectl get clusterrole "${ROLE_NAME}" >/dev/null 2>&1; then
  echo "[INFO] ClusterRole '${ROLE_NAME}' belum terpasang. Menerapkan dari gitops-deployer-role.yaml..."
  YAML_PATH="$(dirname "$0")/../yaml/gitops-deployer-role.yaml"
  if [ ! -f "${YAML_PATH}" ]; then
    YAML_PATH="$(dirname "$0")/gitops-deployer-role.yaml"
  fi
  kubectl apply -f "${YAML_PATH}"
fi

echo "==> 2. Memastikan namespace target '${TARGET_NS}' tersedia..."
kubectl create namespace "${TARGET_NS}" --dry-run=client -o yaml | kubectl apply -f -

echo "==> 3. Membuat ServiceAccount '${SA_NAME}' di namespace '${TARGET_NS}'..."
cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ${SA_NAME}
  namespace: ${TARGET_NS}
  labels:
    app.kubernetes.io/name: gitops-deployer
    app.kubernetes.io/part-of: rbac-governance
    app.kubernetes.io/instance: ${APP_NAME}
    app.kubernetes.io/managed-by: rbac-script
    rbac.internal/managed: "true"
    rbac.internal/category: "bot"
EOF

echo "==> 4. Mengikat ServiceAccount ke ClusterRole '${ROLE_NAME}' via RoleBinding di namespace '${TARGET_NS}'..."
cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ${SA_NAME}-binding
  namespace: ${TARGET_NS}
  labels:
    app.kubernetes.io/name: gitops-deployer
    app.kubernetes.io/part-of: rbac-governance
    app.kubernetes.io/instance: ${APP_NAME}
    app.kubernetes.io/managed-by: rbac-script
    rbac.internal/managed: "true"
    rbac.internal/category: "bot"
subjects:
- kind: ServiceAccount
  name: ${SA_NAME}
  namespace: ${TARGET_NS}
roleRef:
  kind: ClusterRole
  name: ${ROLE_NAME}
  apiGroup: rbac.authorization.k8s.io
EOF

echo "==> 5. Menerbitkan Bearer Token berbatas waktu (${TOKEN_DURATION})..."
TOKEN=$(kubectl create token "${SA_NAME}" -n "${TARGET_NS}" --duration="${TOKEN_DURATION}")

echo "==> 6. Mengemas file kubeconfig CI/CD mandiri..."
CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

KUBECONFIG_FILE="${OUTPUT_DIR}/${SA_NAME}-${TARGET_NS}-kubeconfig.yaml"

kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-cluster "${CLUSTER_NAME}" \
  --server="${CLUSTER_SERVER}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set "clusters.${CLUSTER_NAME}.certificate-authority-data" "${CLUSTER_CA}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-credentials "${SA_NAME}" \
  --token="${TOKEN}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-context "${SA_NAME}-context" \
  --cluster="${CLUSTER_NAME}" \
  --user="${SA_NAME}" \
  --namespace="${TARGET_NS}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" use-context "${SA_NAME}-context"

chmod 600 "${KUBECONFIG_FILE}"

echo ""
echo "========================================================================"
echo "✅ Kubeconfig CI/CD Deployer berhasil dibuat di: ${KUBECONFIG_FILE}"
echo "========================================================================"
echo ""
echo "==> 7. Verifikasi hak operasional & isolasi keamanan:"
SA_SUBJECT="system:serviceaccount:${TARGET_NS}:${SA_NAME}"

echo "--- Hak Operasional di '${TARGET_NS}' (Harus bernilai YES) ---"
echo -n "• Create/Update deployments:   "
kubectl auth can-i --as="${SA_SUBJECT}" create deployments -n "${TARGET_NS}" || true
echo -n "• Create/Update services:      "
kubectl auth can-i --as="${SA_SUBJECT}" create services -n "${TARGET_NS}" || true
echo -n "• Create/Update HTTPRoutes:    "
kubectl auth can-i --as="${SA_SUBJECT}" create httproutes.gateway.networking.k8s.io -n "${TARGET_NS}" || true
echo -n "• Manage ExternalSecrets:      "
kubectl auth can-i --as="${SA_SUBJECT}" create externalsecrets.external-secrets.io -n "${TARGET_NS}" || true

echo ""
echo "--- Batasan Keamanan & Isolasi (Harus bernilai NO) ---"
echo -n "• Read raw secrets:            "
kubectl auth can-i --as="${SA_SUBJECT}" get secrets -n "${TARGET_NS}" || true
echo -n "• Exec container:              "
kubectl auth can-i --as="${SA_SUBJECT}" create pods --subresource=exec -n "${TARGET_NS}" || true
echo -n "• Access other namespaces:     "
kubectl auth can-i --as="${SA_SUBJECT}" get pods -n kube-system || true
echo -n "• Delete namespaces:           "
kubectl auth can-i --as="${SA_SUBJECT}" delete namespaces || true
echo -n "• Modify RBAC:                 "
kubectl auth can-i --as="${SA_SUBJECT}" create rolebindings -n "${TARGET_NS}" || true
echo "========================================================================"
