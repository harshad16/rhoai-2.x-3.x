# RHOAI 2.x to 3.x Migration Scripts

> **⚠️ DISCLAIMER: This script is for Red Hat internal use only**

Automated scripts for testing and performing Red Hat OpenShift AI (RHOAI) operator upgrades from version 2.x to 3.x.

## Overview

These scripts help test the migration workflow for RHOAI workbenches (notebooks) during an operator upgrade. The migration changes the authentication pattern from OAuth-based (2.x) to the new authentication mechanism (3.x).

## Prerequisites

- OpenShift CLI (`oc`) installed
- Logged into OpenShift cluster with appropriate permissions
- RHOAI 2.x operator installed (for initial setup)

## Scripts

### 1. `setup-rhoai-2x-notebooks.sh`
**Purpose:** Create test notebooks with RHOAI 2.x configuration

**What it does:**
- Creates namespace `migration-test`
- Creates 3 notebooks: Jupyter, Code-Server, RStudio (if image available)
- Uses RHOAI 2.x authentication (`inject-oauth`)
- Displays individual route URLs

**Usage:**
```bash
./setup-rhoai-2x-notebooks.sh
```

**Note:** RStudio requires the image to be built first:
```bash
oc start-build rstudio-rhel9-build -n redhat-ods-applications
```

---

### 2. `upgrade-rhoai-operator.sh`
**Purpose:** Upgrade RHOAI operator from 2.x to 3.x

**What it does:**
- Stops all running notebooks
- Updates operator subscription channel to `fast-3.x`
- Approves InstallPlans to force upgrade
- Monitors upgrade progress
- Displays gateway URL

**Usage:**
```bash
./upgrade-rhoai-operator.sh
```

**Configuration:**
```bash
NAMESPACE="migration-test"
TARGET_CHANNEL="fast-3.x"  # Change if needed
```

---

### 3. `migrate-to-rhoai-3x.sh`
**Purpose:** Migrate notebooks to RHOAI 3.x configuration

**What it does:**
- Migrates existing notebooks (in-place patch):
  - Changes `inject-oauth` → `inject-auth`
  - Removes OAuth sidecar container
  - Removes legacy OAuth annotations and finalizers
- Creates new 3.x notebooks (Jupyter, Code-Server)
- Cleans up legacy OAuth clients
- **Optionally starts migrated notebooks**
- Displays gateway URLs for all notebooks

**Usage:**
```bash
./migrate-to-rhoai-3x.sh
```

**Key Changes:**
- Authentication: `oauth-proxy` → `kube-rbac-proxy`
- Access: Individual routes → Gateway URL

---

### 4. `verify-migration.sh`
**Purpose:** Verify migration success with clear PASS/FAIL results

**What it verifies:**
- ✓ RHOAI 3.x operator installed
- ✓ Gateway CR exists
- ✓ Notebooks have `inject-auth: true`
- ✓ Legacy `inject-oauth` removed
- ✓ `kube-rbac-proxy` sidecar present
- ✓ Legacy `oauth-proxy` sidecar removed
- ✓ OAuth clients cleaned up
- ✓ Pod status

**Usage:**
```bash
./verify-migration.sh
```

**Exit codes:**
- `0` - All checks passed
- `1` - One or more checks failed

---

### 5. `cleanup-all-resources.sh`
**Purpose:** Clean up all test resources

**What it does:**
- Deletes all notebooks in namespace
- Deletes all PVCs (and data)
- Deletes services, routes, service accounts
- Optionally deletes namespace

**Usage:**
```bash
./cleanup-all-resources.sh
```

**Warning:** Requires typing `DELETE` to confirm. All data will be permanently lost.

---

## Complete Workflow

```bash
# 1. Setup RHOAI 2.x environment
./setup-rhoai-2x-notebooks.sh

# 2. Upgrade operator to 3.x
./upgrade-rhoai-operator.sh

# 3. Migrate notebooks to 3.x
./migrate-to-rhoai-3x.sh

# 4. Verify migration
./verify-migration.sh

# 5. Clean up (when done testing)
./cleanup-all-resources.sh
```

## Key Differences: RHOAI 2.x vs 3.x

| Aspect | RHOAI 2.x | RHOAI 3.x |
|--------|-----------|-----------|
| **Authentication** | `inject-oauth: true` | `inject-auth: true` |
| **Sidecar** | `oauth-proxy` | `kube-rbac-proxy` |
| **Access** | Individual routes per notebook | Central Gateway URL |
| **URL Pattern** | `https://<notebook>-<ns>.apps...` | `https://<gateway>/notebook/<ns>/<name>` |

## Configuration

All scripts use these default values (configurable at the top of each script):

```bash
NAMESPACE="migration-test"
STORAGE_CLASS="standard-csi"
PVC_SIZE="5Gi"
```

## Troubleshooting

**Notebooks fail to start after migration:**
- Ensure migration completed: `./verify-migration.sh`
- Check notebook controller logs: `oc logs -n redhat-ods-applications -l app.kubernetes.io/name=notebook-controller`

**RStudio notebook not created:**
- Build the image: `oc start-build rstudio-rhel9-build -n redhat-ods-applications`
- Check build status: `oc get build -n redhat-ods-applications | grep rstudio`

**Operator upgrade stuck:**
- Check InstallPlan: `oc get installplan -n redhat-ods-operator`
- Check CSV: `oc get csv -n redhat-ods-operator`

## Notes

- All scripts include color-coded output for better readability
- Scripts use `set -e` to exit on errors (except verify script)
- ServiceAccounts are automatically created by notebook-controller
- Gateway CR is in `openshift-ingress` namespace (RHOAI 3.x)

## License

Internal use for RHOAI migration testing.

