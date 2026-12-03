# 🛡️ Kubernetes RBAC Governance

Panduan tata kelola akses **Role-Based Access Control (RBAC)** untuk kluster Kubernetes yang terstruktur, aman, dan mudah diaudit.

Saat ini implementasi mencakup **3 profil operasional**:
1. 🚨 **`breakglass-admin`** — Akses darurat operasional (*diterapkan manual di luar Kustomize/ArgoCD*).
2. 🛠️ **`platform-operator`** — Operasional harian tim SRE / DevOps (*via Kustomize/ArgoCD*).
3. 🕵️ **`cluster-auditor`** — Audit keamanan, inspeksi RBAC, dan monitoring *read-only* (*via Kustomize/ArgoCD*).

> [!NOTE]
> Role lainnya (`namespace-admin`, `gitops-deployer`, `bot-ai-namespace`, dan `bot-app-restarter`) disiapkan di folder `yaml/` dan `sh/`, tetapi **belum diaktifkan** di [kustomization.yaml](kustomization.yaml) karena akan dideploy belakangan. Sementara `breakglass-admin` **sengaja dikelola di luar Kustomize/ArgoCD** agar tetap independen saat darurat dan tidak di-recreate otomatis oleh ArgoCD `selfHeal` jika sewaktu-waktu harus dicabut.

---

## 📑 Daftar Isi

- [Prasyarat & Struktur Folder](#-prasyarat--struktur-folder)
- [Posisi Konfigurasi](#-posisi-konfigurasi)
- [1. Role: Break-Glass Admin (`breakglass-admin`)](#1-role-break-glass-admin-breakglass-admin)
- [2. Role: Platform Operator (`platform-operator`)](#2-role-platform-operator-platform-operator)
- [3. Role: Cluster Auditor (`cluster-auditor`)](#3-role-cluster-auditor-cluster-auditor)
- [4. Role: Bot AI Pembuat Namespace (`bot-ai-namespace`)](#4-role-bot-ai-pembuat-namespace-bot-ai-namespace)
- [Role Lainnya (Dideploy Belakangan)](#-role-lainnya-dideploy-belakangan)

---

## 📂 Prasyarat & Struktur Folder

### Prasyarat Eksekusi
Seluruh setup awal dijalankan dari mesin manajemen Linux / terminal yang sudah terhubung ke kluster menggunakan **Admin Default (`cluster-admin`)** serta memiliki `kubectl`, `openssl`, dan `base64` (GNU coreutils). Untuk fitur `ValidatingAdmissionPolicy` pada `guard-bot-ai-namespace`, kluster memerlukan **Kubernetes >= v1.30** (`admissionregistration.k8s.io/v1`).

### Struktur Direktori
```text
k8s-rbac-governance/
├── README.md                                  # Panduan penerapan per role
├── kustomization.yaml                         # ⭐ Titik kontrol Kustomize/ArgoCD (platform-operator & cluster-auditor)
│
├── yaml/                                      # 📄 Manifest Kubernetes RBAC
│   ├── breakglass-admin-binding.yaml          # [Manual / Non-Kustomize] Binding darurat cluster-admin
│   ├── platform-operator-role.yaml            # [Aktif - Kustomize] ClusterRole SRE/DevOps harian
│   ├── cluster-auditor-role.yaml              # [Aktif - Kustomize] ClusterRole audit read-only
│   ├── gitops-deployer-role.yaml              # [Belakangan] ClusterRole CI/CD pipeline
│   ├── bot-ai-namespace.yaml                  # [Belakangan] Micro-role bot AI namespace
│   ├── guard-bot-ai-namespace.yaml            # [Belakangan] ValidatingAdmissionPolicy CEL
│   └── bot-app-restarter.yaml                 # [Belakangan] Role terkunci resourceNames
│
└── sh/                                        # 🐚 Script Otomasi Pembuatan Kubeconfig
    ├── generate-breakglass-kubeconfig.sh      # Script khusus breakglass-admin (1 tahun)
    ├── create-user.sh                         # ⭐ Script satu pintu (Interaktif & CLI untuk operator/auditor)
    ├── generate-user-kubeconfig.sh            # Script khusus platform-operator
    ├── generate-auditor-kubeconfig.sh         # Script khusus cluster-auditor
    ├── generate-namespace-admin-kubeconfig.sh # [Belakangan] Script namespace-admin + PSA
    └── generate-deployer-kubeconfig.sh        # [Belakangan] Script CI/CD deployer
```

---

## 📍 Posisi Konfigurasi

| Lapisan | Lokasi / Perintah Cek | Fungsi |
| :--- | :--- | :--- |
| **1. Manifest RBAC (Git)** | [yaml/breakglass-admin-binding.yaml](yaml/breakglass-admin-binding.yaml)<br>[yaml/platform-operator-role.yaml](yaml/platform-operator-role.yaml)<br>[yaml/cluster-auditor-role.yaml](yaml/cluster-auditor-role.yaml) | Mendefinisikan `ClusterRole` & `ClusterRoleBinding` |
| **2. Aktivasi Kustomize / ArgoCD (Git)** | [kustomization.yaml](kustomization.yaml) | Menentukan manifest mana saja yang otomatis disinkronkan oleh **ArgoCD** dari `path: .` |
| **3. State Kluster (API Server)** | `kubectl get clusterrole,clusterrolebinding -l rbac.internal/managed=true` | Objek aktif di kluster yang terkelola oleh modul RBAC ini |
| **4. Kredensial User (Klien)** | `./certs/<namauser>-<role>-kubeconfig.yaml`<br>`./certs/breakglass-kubeconfig.yaml` | File kubeconfig mandiri (*standalone*) untuk klien/brankas |

### 🔄 Sinkronisasi Otomatis via ArgoCD (Untuk Role Aktif)
`platform-operator` dan `cluster-auditor` dikelola secara deklaratif melalui **ArgoCD**. Jika `Application` ArgoCD untuk repositori ini belum dibuat di kluster, terapkan 1x (atau buat via ArgoCD UI) dengan konfigurasi berikut:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: rbac
  namespace: argocd
spec:
  project: default # Disarankan gunakan AppProject khusus infrastruktur jika ada user non-admin di ArgoCD
  source:
    repoURL: https://git.example.com/org/gitops.git
    targetRevision: HEAD
    path: .
  destination:
    server: https://kubernetes.default.svc
    # namespace dikosongkan karena ClusterRole bersifat cluster-scoped (atau isi 'default' jika form UI mewajibkan)
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

### 🏷️ Standar Label & Inspeksi Cepat
Seluruh manifest YAML dan objek yang dibuat oleh script otomatis diberi label standar berikut:
- `rbac.internal/managed: "true"` — Menandai objek RBAC yang dikelola lewat repository ini.
- `rbac.internal/category: "<kategori>"` — Mengelompokkan jenis subjek:
  - `human` (`breakglass-admin`, `platform-operator`, `namespace-admin`)
  - `auditor` (`cluster-auditor`)
  - `bot` (`gitops-deployer`, `bot-ai-namespace`, `bot-app-restarter`)

```bash
# Lihat semua RBAC terkelola di kluster
kubectl get clusterrole,clusterrolebinding,role,rolebinding -A -l rbac.internal/managed=true

# Filter berdasarkan kategori subjek
kubectl get clusterrolebinding -l rbac.internal/category=human
kubectl get clusterrolebinding -l rbac.internal/category=auditor
kubectl get rolebinding -A -l rbac.internal/category=bot
```

---

## 1. Role: Break-Glass Admin (`breakglass-admin`)

Secara default, Kubernetes memiliki `super-admin.conf` dan `admin.conf`. Kredensial **`breakglass-admin`** dibuat sebagai akun darurat operasional (`ClusterRoleBinding` ke `cluster-admin`) agar akses darurat dapat diaudit dan dicabut via RBAC jika sewaktu-waktu bocor, sementara `super-admin.conf` cukup disimpan offline di brankas.

| Kredensial | Identitas (`CN` / `O`) | Bypass RBAC? | Peruntukan Ideal |
| :--- | :--- | :---: | :--- |
| `super-admin.conf` | `kubernetes-super-admin` / `system:masters` | **Ya** *(hardcoded)* | Pemulihan terakhir (*last resort*) jika RBAC rusak total. Simpan di brankas offline. |
| `admin.conf` | `kubernetes-admin` / `kubeadm:cluster-admins` | Tidak *(via `ClusterRoleBinding`)* | Operasional internal `kubeadm` di node control plane (`upgrade` / `certs renew`). |
| **`breakglass-admin`** | `breakglass-admin` / `breakglass-admins` | Tidak *(via `ClusterRoleBinding`)* | Akses darurat operasional oleh engineer saat akses harian bermasalah. |

* **Manifest**: [yaml/breakglass-admin-binding.yaml](yaml/breakglass-admin-binding.yaml)
* **Masa Berlaku Sertifikat**: 1 Tahun

### Cara Penerapan Break-Glass Admin

#### Langkah 1: Pasang `ClusterRoleBinding` Secara Manual (Di Luar Kustomize/ArgoCD)
> [!IMPORTANT]
> `breakglass-admin-binding.yaml` **tidak termasuk** dalam `kustomization.yaml` agar akses darurat independen dari ArgoCD dan bisa dicabut seketika tanpa dibuat ulang otomatis oleh `selfHeal`.

```bash
# Terapkan langsung secara manual (atau dilewati jika langsung menjalankan script di Langkah 2)
kubectl apply -f yaml/breakglass-admin-binding.yaml
```

#### Langkah 2: Buat Kredensial & File Kubeconfig Darurat

##### Cara Otomatis (Direkomendasikan)
```bash
# Output tersimpan di ./certs/breakglass-kubeconfig.yaml (validitas 1 tahun)
./sh/generate-breakglass-kubeconfig.sh ./certs
```

##### Cara Manual (Step-by-Step)
```bash
# 1. Buat private key dan CSR
openssl genrsa -out breakglass-admin.key 2048
openssl req -new -key breakglass-admin.key \
  -out breakglass-admin.csr \
  -subj "/CN=breakglass-admin/O=breakglass-admins"

# 2. Daftarkan dan setujui CSR melalui API Kubernetes (Masa aktif 1 tahun)
CSR_BASE64=$(base64 -w 0 breakglass-admin.csr)
cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: breakglass-admin-csr
  labels:
    rbac.internal/managed: "true"
    rbac.internal/category: "human"
spec:
  request: ${CSR_BASE64}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 31536000
  usages:
  - client auth
EOF

kubectl certificate approve breakglass-admin-csr
kubectl get csr breakglass-admin-csr -o jsonpath='{.status.certificate}' | base64 -d > breakglass-admin.crt

# 3. Pastikan binding terpasang
kubectl apply -f yaml/breakglass-admin-binding.yaml

# 4. Susun file kubeconfig khusus break-glass
CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

kubectl config --kubeconfig=breakglass-kubeconfig.yaml set-cluster "${CLUSTER_NAME}" --server="${CLUSTER_SERVER}"
kubectl config --kubeconfig=breakglass-kubeconfig.yaml set "clusters.${CLUSTER_NAME}.certificate-authority-data" "${CLUSTER_CA}"
kubectl config --kubeconfig=breakglass-kubeconfig.yaml set-credentials breakglass-admin \
  --client-certificate=breakglass-admin.crt \
  --client-key=breakglass-admin.key \
  --embed-certs=true
kubectl config --kubeconfig=breakglass-kubeconfig.yaml set-context breakglass-context \
  --cluster="${CLUSTER_NAME}" \
  --user=breakglass-admin
kubectl config --kubeconfig=breakglass-kubeconfig.yaml use-context breakglass-context
chmod 600 breakglass-kubeconfig.yaml
```

#### Langkah 3: Penyimpanan & Penggunaan Saat Darurat
> [!IMPORTANT]
> **Jangan dipakai untuk operasional harian.** Simpan `./certs/breakglass-kubeconfig.yaml` di password manager terenkripsi / brankas tim Platform, dan hapus salinan lokal sementara bila sudah tersimpan di vault.

```bash
# Hanya saat keadaan darurat:
kubectl --kubeconfig=./certs/breakglass-kubeconfig.yaml get nodes
```

#### Langkah 4: Verifikasi & Pencabutan Darurat
```bash
# Cek hak penuh (harus "yes"):
kubectl auth can-i --as=breakglass-admin '*' '*' --all-namespaces

# Jika sertifikat bocor/disalahgunakan, cabut akses seketika dengan menghapus binding:
kubectl delete clusterrolebinding breakglass-admin-binding
```

---

## 2. Role: Platform Operator (`platform-operator`)

Dirancang untuk **engineer SRE / DevOps / admin kluster harian**. Memberikan kontrol penuh operasional workload, storage, jaringan, dan maintenance node (`cordon`/`drain`), namun mengunci 4 area kritis agar tidak terjadi kebocoran data atau kerusakan fatal.

* **Manifest**: [yaml/platform-operator-role.yaml](yaml/platform-operator-role.yaml)
* **Masa Berlaku Sertifikat**: 1 Tahun (31.536.000 detik)

### Matriks Hak Akses Platform Operator

| Area Akses | Status | Cakupan Operasional |
| :--- | :---: | :--- |
| **Workload & Scaling** | Read + Write + Delete | `pods`, `deployments`, `statefulsets`, `daemonsets`, `replicasets`, `jobs`, `cronjobs`, `hpa`, `pdb` |
| **Maintenance Node** | Read + Update + Evict | `cordon`/`uncordon`, `taint`, `label`, `drain` (`pods/eviction`), metrik (`kubectl top`) |
| **Namespace & Storage** | Read + Create + Update | Buat/update `namespaces`, kelola `pv`, `pvc`, `storageclasses`, `resourcequotas`, `limitranges`, `ingresses`, `networkpolicies` |
| **RBAC & CRD** | Read-only (`get/list/watch`) | Audit konfigurasi RBAC & CRD tanpa celah eskalasi hak akses |
| **Data Sensitif & Shell** | ❌ **Denied All** | `secrets`, `pods/exec`, `pods/attach`, `pods/portforward`, `serviceaccounts/token`, `delete nodes`, `delete namespaces` |

### Cara Penerapan Platform Operator

#### Langkah 1: Pastikan `ClusterRole` Tersinkron via ArgoCD
Pastikan file [platform-operator-role.yaml](yaml/platform-operator-role.yaml) sudah didaftarkan di [kustomization.yaml](kustomization.yaml).

```bash
# 1. Cek status sinkronisasi ArgoCD untuk aplikasi rbac
kubectl get application rbac -n argocd

# 2. Pastikan ClusterRole platform-operator sudah aktif di kluster
kubectl get clusterrole platform-operator
```

> [!TIP]
> Jika ingin menguji coba langsung secara lokal sebelum di-push ke Git (atau sebelum Application ArgoCD dibuat), Anda tetap dapat menerapkan sementara dengan: `kubectl apply -k .`.

#### Langkah 2: Buat User & File Kubeconfig

##### Cara Otomatis (Direkomendasikan)
Menggunakan script satu pintu [create-user.sh](sh/create-user.sh) (otomatis membuat key, CSR, approve, binding, kubeconfig, dan verifikasi):
```bash
# Mode 1 baris (ganti <USER> dengan nama user, output ke ./certs/<USER>-platform-operator-kubeconfig.yaml)
./sh/create-user.sh operator <USER>

# Atau mode interaktif (tinggal pilih menu)
./sh/create-user.sh
```
*(Alternatif script langsung: `./sh/generate-user-kubeconfig.sh <USER> ./certs` -> menghasilkan `./certs/<USER>-kubeconfig.yaml`).*

##### Cara Manual (Step-by-Step)
```bash
USER_NAME="<USER>" # Ganti dengan nama user yang akan dibuat

# 1. Buat direktori kerja sementara untuk key/CSR/kubeconfig
mkdir -p "./certs/${USER_NAME}" && cd "./certs/${USER_NAME}"

# 2. Buat private key dan CSR
openssl genrsa -out "${USER_NAME}.key" 2048
openssl req -new -key "${USER_NAME}.key" \
  -out "${USER_NAME}.csr" \
  -subj "/CN=${USER_NAME}/O=platform-operators"

# 3. Daftarkan dan setujui CSR di Kubernetes (Masa aktif 1 tahun)
CSR_BASE64=$(base64 -w 0 "${USER_NAME}.csr")
cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${USER_NAME}-platform-operator-csr
  labels:
    rbac.internal/managed: "true"
    rbac.internal/category: "human"
spec:
  request: ${CSR_BASE64}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 31536000
  usages:
  - client auth
EOF

kubectl certificate approve "${USER_NAME}-platform-operator-csr"
kubectl get csr "${USER_NAME}-platform-operator-csr" -o jsonpath='{.status.certificate}' | base64 -d > "${USER_NAME}.crt"

# 4. Bind user ke ClusterRole platform-operator dengan label standar
cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: platform-operator-${USER_NAME}
  labels:
    app.kubernetes.io/name: platform-operator
    app.kubernetes.io/part-of: rbac-governance
    rbac.internal/managed: "true"
    rbac.internal/category: "human"
subjects:
- kind: User
  name: ${USER_NAME}
  apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: platform-operator
  apiGroup: rbac.authorization.k8s.io
EOF

# 5. Susun file kubeconfig mandiri
CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

KUBECONFIG_FILE="${USER_NAME}-platform-operator-kubeconfig.yaml"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-cluster "${CLUSTER_NAME}" --server="${CLUSTER_SERVER}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set "clusters.${CLUSTER_NAME}.certificate-authority-data" "${CLUSTER_CA}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-credentials "${USER_NAME}" \
  --client-certificate="${USER_NAME}.crt" \
  --client-key="${USER_NAME}.key" \
  --embed-certs=true
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-context "${USER_NAME}-context" \
  --cluster="${CLUSTER_NAME}" \
  --user="${USER_NAME}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" use-context "${USER_NAME}-context"
chmod 600 "${KUBECONFIG_FILE}"
```

#### Langkah 3: Cara Menggunakan di Laptop Engineer
```bash
# Menggunakan flag --kubeconfig (ganti <USER> dengan nama user)
kubectl --kubeconfig=<USER>-platform-operator-kubeconfig.yaml get nodes

# Atau set environment variable
export KUBECONFIG=$(pwd)/<USER>-platform-operator-kubeconfig.yaml
kubectl get pods -A
```

#### Langkah 4: Verifikasi Hak Akses & Batasan

> [!NOTE]
> Pilih salah satu cara pengecekan:
> - **Pakai kubeconfig user langsung:** gunakan `--kubeconfig=...` **tanpa** `--as=...`.
> - **Pakai kubeconfig Admin Default:** gunakan `--as="${USER_NAME}"` *(jangan digabung dengan `--kubeconfig` user karena user non-admin tidak punya hak `impersonate`)*.

```bash
# Opsi A: Cek langsung menggunakan kubeconfig user (TANPA --as)
KCFG="<USER>-platform-operator-kubeconfig.yaml" # Sesuaikan dengan path file kubeconfig Anda

# Harus bernilai "yes" (Operasional Harian):
kubectl --kubeconfig="${KCFG}" auth can-i patch nodes -A
kubectl --kubeconfig="${KCFG}" auth can-i create pods --subresource=eviction -n default
kubectl --kubeconfig="${KCFG}" auth can-i create deployments -n default
kubectl --kubeconfig="${KCFG}" auth can-i delete pods -n default

# Harus bernilai "no" (Batasan Keamanan Kritis):
kubectl --kubeconfig="${KCFG}" auth can-i get secrets -A
kubectl --kubeconfig="${KCFG}" auth can-i create pods --subresource=exec -n default
kubectl --kubeconfig="${KCFG}" auth can-i delete nodes -A
kubectl --kubeconfig="${KCFG}" auth can-i delete namespaces -A
kubectl --kubeconfig="${KCFG}" auth can-i create clusterrolebindings -A

# Opsi B: Jika mengecek dari terminal Admin Default, cukup gunakan --as=<USER>
# kubectl auth can-i --as="<USER>" patch nodes
```

---

## 3. Role: Cluster Auditor (`cluster-auditor`)

Dirancang untuk **tim audit keamanan, kepatuhan (*compliance*), pengawas internal, dan agent analitik/monitoring**. Berbeda dari `ClusterRole/view` bawaan Kubernetes, `cluster-auditor` dapat melihat struktur kluster (`nodes`, `storageclasses`, `rbacs`, `validatingadmissionpolicies`, dan `metrics.k8s.io`), tetapi tetap bersifat **strictly read-only** tanpa akses `Secrets` maupun `exec`.

* **Manifest**: [yaml/cluster-auditor-role.yaml](yaml/cluster-auditor-role.yaml)
* **Masa Berlaku Sertifikat**: 1 Tahun (31.536.000 detik)

### Matriks Hak Akses Cluster Auditor

| Area Akses | Status | Cakupan Inspeksi |
| :--- | :---: | :--- |
| **Workload, Log & Event** | Read-only (`get/list/watch`) | `pods`, `pods/log`, `pods/status`, `deployments`, `statefulsets`, `daemonsets`, `jobs`, `cronjobs`, `events` |
| **Infrastruktur & Storage** | Read-only (`get/list/watch`) | `nodes`, `namespaces`, `pv`, `pvc`, `storageclasses`, `ingresses`, `networkpolicies` |
| **RBAC, Policy & CRD** | Read-only (`get/list/watch`) | `roles`, `rolebindings`, `clusterroles`, `clusterrolebindings`, `validatingadmissionpolicies`, webhooks, `crd` |
| **Metrik Kluster** | Read-only (`get/list`) | `metrics.k8s.io` (`nodes`, `pods` untuk `kubectl top`) |
| **Write, Secrets & Shell** | ❌ **Denied All** | `secrets`, `pods/exec`, `pods/attach`, `pods/portforward`, `nodes/proxy`, serta seluruh aksi `create/update/patch/delete` |

### Cara Penerapan Cluster Auditor

#### Langkah 1: Pastikan `ClusterRole` Tersinkron via ArgoCD
Pastikan file [cluster-auditor-role.yaml](yaml/cluster-auditor-role.yaml) sudah didaftarkan di [kustomization.yaml](kustomization.yaml).
```bash
# 1. Cek status sinkronisasi ArgoCD untuk aplikasi rbac
kubectl get application rbac -n argocd

# 2. Pastikan ClusterRole cluster-auditor sudah aktif di kluster
kubectl get clusterrole cluster-auditor
```

> [!TIP]
> Untuk uji coba lokal sebelum di-push ke Git, Anda dapat menjalankannya sementara dengan: `kubectl apply -k .`.

#### Langkah 2: Buat User & File Kubeconfig

##### Cara Otomatis (Direkomendasikan)
Menggunakan script satu pintu [create-user.sh](sh/create-user.sh):
```bash
# Mode 1 baris (output ke ./certs/tim-audit-cluster-auditor-kubeconfig.yaml)
./sh/create-user.sh auditor tim-audit

# Atau mode interaktif
./sh/create-user.sh
```
*(Alternatif script khusus: `./sh/generate-auditor-kubeconfig.sh tim-audit ./certs` -> menghasilkan `./certs/tim-audit-kubeconfig.yaml`).*

##### Cara Manual (Step-by-Step)
```bash
USER_NAME="tim-audit"
# 1. Buat direktori kerja untuk file key/CSR/kubeconfig
mkdir -p "./certs/${USER_NAME}" && cd "./certs/${USER_NAME}"

# 2. Buat private key dan CSR
openssl genrsa -out "${USER_NAME}.key" 2048
openssl req -new -key "${USER_NAME}.key" \
  -out "${USER_NAME}.csr" \
  -subj "/CN=${USER_NAME}/O=security-auditors"

# 3. Daftarkan dan setujui CSR di Kubernetes (Masa aktif 1 tahun)
CSR_BASE64=$(base64 -w 0 "${USER_NAME}.csr")
cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${USER_NAME}-cluster-auditor-csr
  labels:
    rbac.internal/managed: "true"
    rbac.internal/category: "auditor"
spec:
  request: ${CSR_BASE64}
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 31536000
  usages:
  - client auth
EOF

kubectl certificate approve "${USER_NAME}-cluster-auditor-csr"
kubectl get csr "${USER_NAME}-cluster-auditor-csr" -o jsonpath='{.status.certificate}' | base64 -d > "${USER_NAME}.crt"

# 4. Ikat user ke ClusterRole cluster-auditor dengan label standar
cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: cluster-auditor-${USER_NAME}
  labels:
    app.kubernetes.io/name: cluster-auditor
    app.kubernetes.io/part-of: rbac-governance
    rbac.internal/managed: "true"
    rbac.internal/category: "auditor"
subjects:
- kind: User
  name: ${USER_NAME}
  apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: cluster-auditor
  apiGroup: rbac.authorization.k8s.io
EOF

# 5. Susun file kubeconfig mandiri
CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

KUBECONFIG_FILE="${USER_NAME}-cluster-auditor-kubeconfig.yaml"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-cluster "${CLUSTER_NAME}" --server="${CLUSTER_SERVER}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set "clusters.${CLUSTER_NAME}.certificate-authority-data" "${CLUSTER_CA}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-credentials "${USER_NAME}" \
  --client-certificate="${USER_NAME}.crt" \
  --client-key="${USER_NAME}.key" \
  --embed-certs=true
kubectl config --kubeconfig="${KUBECONFIG_FILE}" set-context "${USER_NAME}-context" \
  --cluster="${CLUSTER_NAME}" \
  --user="${USER_NAME}"
kubectl config --kubeconfig="${KUBECONFIG_FILE}" use-context "${USER_NAME}-context"
chmod 600 "${KUBECONFIG_FILE}"
```

#### Langkah 3: Cara Menggunakan di Laptop Auditor
```bash
# Menggunakan flag --kubeconfig
kubectl --kubeconfig=tim-audit-cluster-auditor-kubeconfig.yaml get pods -A

# Atau set environment variable
export KUBECONFIG=$(pwd)/tim-audit-cluster-auditor-kubeconfig.yaml
kubectl get clusterrolebindings
```

#### Langkah 4: Verifikasi Hak Akses & Batasan

> [!NOTE]
> Jika mengecek menggunakan kubeconfig auditor langsung, gunakan `--kubeconfig=...` **tanpa** `--as=...`. Flag `--as=...` hanya dipakai jika Anda menjalankan perintah dari terminal Admin Default.

```bash
# Opsi A: Cek langsung menggunakan kubeconfig auditor (TANPA --as)
KCFG="tim-audit-cluster-auditor-kubeconfig.yaml"

# Harus bernilai "yes" (Inspeksi & Audit):
kubectl --kubeconfig="${KCFG}" auth can-i get pods -A
kubectl --kubeconfig="${KCFG}" auth can-i get nodes -A
kubectl --kubeconfig="${KCFG}" auth can-i get roles -A
kubectl --kubeconfig="${KCFG}" auth can-i get clusterroles -A
kubectl --kubeconfig="${KCFG}" auth can-i get validatingadmissionpolicies -A
kubectl --kubeconfig="${KCFG}" auth can-i get pods --subresource=log -n kube-system

# Harus bernilai "no" (Batasan Keamanan):
kubectl --kubeconfig="${KCFG}" auth can-i get secrets -A
kubectl --kubeconfig="${KCFG}" auth can-i create pods --subresource=exec -n default
kubectl --kubeconfig="${KCFG}" auth can-i create deployments -n default
kubectl --kubeconfig="${KCFG}" auth can-i delete pods -n default
kubectl --kubeconfig="${KCFG}" auth can-i create clusterrolebindings -A

# Opsi B: Jika mengecek dari terminal Admin Default, gunakan --as=tim-audit
# kubectl auth can-i --as="tim-audit" get pods -A
```

---

## 4. Role: Bot AI Pembuat Namespace (`bot-ai-namespace`)

*(Status: Disiapkan di `yaml/`, diaktifkan di `kustomization.yaml` saat bot AI siap dijalankan)*

Profil ini dirancang untuk **agent AI atau bot otomasi** yang bertugas membuat `Namespace` pengembangan secara otomatis, dengan pembatasan ketat melalui **2 lapisan pengaman**:
1. **Lapisan RBAC** ([bot-ai-namespace.yaml](yaml/bot-ai-namespace.yaml)): Hanya memberi izin `get`, `list`, dan `create` pada `namespaces` untuk `ServiceAccount` `bot-ai-namespace` di namespace `automation-bots` (tidak boleh `delete`, `update`, `patch`, maupun mengakses resource lain).
2. **Lapisan Guardrail Admission** ([guard-bot-ai-namespace.yaml](yaml/guard-bot-ai-namespace.yaml)): `ValidatingAdmissionPolicy` berbasis CEL yang memeriksa isi `Namespace` sebelum dibuat dan **menolak (`Deny`)** jika tidak memenuhi seluruh syarat berikut:

| Aturan Validasi (CEL) | Syarat Wajib | Pesan Penolakan Jika Melanggar |
| :--- | :--- | :--- |
| **Pola Nama** | Berakhiran `-dev` (`*-dev`, misal `sample-app-dev`) | *"Bot hanya diizinkan membuat namespace berakhiran '-dev' (pola '*-dev')."* |
| **Label Audit** | `managed-by: ai-agent` | *"Namespace wajib memiliki label managed-by=ai-agent untuk pelacakan audit."* |
| **Label Keamanan Pod (PSA)** | `pod-security.kubernetes.io/enforce` *(misal `baseline` atau `restricted`)* | *"Namespace buatan bot wajib menyertakan label pod-security.kubernetes.io/enforce."* |

* **Manifest RBAC**: [yaml/bot-ai-namespace.yaml](yaml/bot-ai-namespace.yaml)
* **Manifest Guardrail**: [yaml/guard-bot-ai-namespace.yaml](yaml/guard-bot-ai-namespace.yaml)

### Cara Penerapan Bot AI Pembuat Namespace

#### Langkah 1: Pastikan `ClusterRole` Tersinkron via ArgoCD
Pastikan untuk file [bot-ai-namespace.yaml](yaml/bot-ai-namespace.yaml) dan [guard-bot-ai-namespace.yaml](yaml/guard-bot-ai-namespace.yaml) sudah diaktifkan di [kustomization.yaml](kustomization.yaml) 

```bash
# 1. Cek status sinkronisasi ArgoCD untuk aplikasi rbac
kubectl get application rbac -n argocd

# 2. Verifikasi kedua rules sudah dipasang
kubectl get clusterrole bot-ai-namespace
kubectl get validatingadmissionpolicy guard-bot-ai-namespace
```
> [!TIP]
> Jika ingin menguji coba langsung secara lokal sebelum di-push ke Git (atau sebelum Application ArgoCD dibuat), Anda tetap dapat menerapkan sementara dengan: `kubectl apply -k .`.

#### Langkah 2: Siapkan Namespace & `ServiceAccount` Bot
Karena binding pada `bot-ai-namespace.yaml` mengikat subjek `ServiceAccount: bot-ai-namespace` di namespace `automation-bots`, buat namespace dan `ServiceAccount`-nya:

```bash
# 1. Buat namespace automation-bots dan ServiceAccount bot
kubectl create namespace automation-bots --dry-run=client -o yaml | kubectl apply -f -
kubectl create serviceaccount bot-ai-namespace -n automation-bots --dry-run=client -o yaml | kubectl apply -f -
```

- **Jika Bot AI berjalan di dalam kluster (Pod):** Cukup pasang `serviceAccountName: bot-ai-namespace` pada `Pod`/`Deployment` bot di namespace `automation-bots`.
- **Jika Bot AI berjalan di luar kluster:** Buat kubeconfig berbatas waktu menggunakan token `ServiceAccount`:
  ```bash
  TOKEN=$(kubectl create token bot-ai-namespace -n automation-bots --duration=720h) # 30 Hari
  CLUSTER_NAME=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
  CLUSTER_SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  CLUSTER_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')

  KCFG="./certs/bot-ai-namespace-kubeconfig.yaml"
  kubectl config --kubeconfig="${KCFG}" set-cluster "${CLUSTER_NAME}" --server="${CLUSTER_SERVER}"
  kubectl config --kubeconfig="${KCFG}" set "clusters.${CLUSTER_NAME}.certificate-authority-data" "${CLUSTER_CA}"
  kubectl config --kubeconfig="${KCFG}" set-credentials bot-ai-namespace --token="${TOKEN}"
  kubectl config --kubeconfig="${KCFG}" set-context bot-ai-context --cluster="${CLUSTER_NAME}" --user=bot-ai-namespace
  kubectl config --kubeconfig="${KCFG}" use-context bot-ai-context
  chmod 600 "${KCFG}"
  ```

#### Langkah 3: Verifikasi RBAC & Uji Guardrail CEL

```bash
SA="system:serviceaccount:automation-bots:bot-ai-namespace"

# 1. Cek batas izin RBAC
kubectl auth can-i --as="${SA}" create namespaces -A   # Harus: yes
kubectl auth can-i --as="${SA}" delete namespaces -A   # Harus: no
kubectl auth can-i --as="${SA}" get secrets -A         # Harus: no

# 2. Uji POSITIF — Harus BERHASIL (nama *-dev + label managed-by & PSA lengkap)
cat <<EOF | kubectl --as="${SA}" create -f -
apiVersion: v1
kind: Namespace
metadata:
  name: sample-app-dev
  labels:
    managed-by: ai-agent
    pod-security.kubernetes.io/enforce: baseline
EOF

# 3. Uji NEGATIF — Harus DITOLAK oleh guard-bot-ai-namespace (bukan akhiran -dev / tanpa label)
kubectl --as="${SA}" create namespace sample-app-prod
# Output yang diharapkan:
# Error from server (Forbidden): ... ValidatingAdmissionPolicy 'guard-bot-ai-namespace' ...
# Bot hanya diizinkan membuat namespace berakhiran '-dev' (pola '*-dev').

# 4. Bersihkan namespace uji coba (menggunakan akun Admin/Platform Operator tidak bisa delete ns, pakai Admin Default)
kubectl delete namespace sample-app-dev
```

---

## 🔮 Role Lainnya (Dideploy Belakangan)

File manifest dan script untuk profil berikut juga sudah disiapkan tetapi sengaja **tidak diaktifkan** di [kustomization.yaml](kustomization.yaml). Saat nanti siap diterapkan:

| Role / Profil | Peruntukan | Manifest | Script Otomasi |
| :--- | :--- | :--- | :--- |
| **`namespace-admin`** | Tech lead / owner aplikasi per namespace (+ proteksi PSA) | *(Menggunakan ClusterRole bawaan `admin`)* | [generate-namespace-admin-kubeconfig.sh](sh/generate-namespace-admin-kubeconfig.sh) |
| **`gitops-deployer`** | CI/CD runner (GitLab/GitHub/Argo) terisolasi per namespace | [gitops-deployer-role.yaml](yaml/gitops-deployer-role.yaml) | [generate-deployer-kubeconfig.sh](sh/generate-deployer-kubeconfig.sh) |
| **`bot-app-restarter`** | Bot restarter deployment tunggal terkunci `resourceNames` *(sesuaikan `namespace`, `resourceNames`, dan pastikan SA di `automation-bots` sudah ada)* | [bot-app-restarter.yaml](yaml/bot-app-restarter.yaml) | *(Apply langsung sesuai kebutuhan)* |

**Cara mengaktifkan nanti:**
1. Buka [kustomization.yaml](kustomization.yaml) dan hapus tanda komentar `#` pada manifest yang ingin diaktifkan.
2. Jalankan `kubectl apply -k .`, lalu jalankan script generator kubeconfig terkait.
