#!/bin/bash

################################################################################
# DISCLAIMER: This script is for Red Hat internal use only
################################################################################

################################################################################
# RHOAI 2.x to 3.x Migration Script
# 
# Purpose: Migrate existing workbenches from RHOAI 2.x to 3.x
# This script performs in-place migration and creates new 3.x notebooks
#
# Prerequisites:
#   1. OpenShift CLI (oc) installed and configured
#   2. Logged into OpenShift cluster with appropriate permissions
#   3. RHOAI operator upgraded to 3.x
#   4. All notebooks must be STOPPED before running this script
#
# What this script does:
#   - Migrates existing 2.x notebooks (Jupyter, Code-Server, RStudio)
#   - Creates new 3.x notebooks (Jupyter, Code-Server)
#   - Removes legacy OAuth clients
#   - Optionally starts migrated notebooks (removes stop annotation)
#   - Displays gateway URLs for accessing notebooks
################################################################################

set -e  # Exit on error

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# Configuration variables
NAMESPACE="migration-test"
STORAGE_CLASS="standard-csi"
PVC_SIZE="5Gi"

# Existing notebook names (from 2.x setup)
JUPYTER_NAME="jupyter-notebook"
CODESERVER_NAME="codeserver-notebook"
RSTUDIO_NAME="rstudio-notebook"

# New notebook names (3.x configuration)
JUPYTER_NEW_NAME="jupyter-notebook-new"
CODESERVER_NEW_NAME="codeserver-notebook-new"

# Image URLs (same as 2.x)
JUPYTER_IMAGE="image-registry.openshift-image-registry.svc:5000/redhat-ods-applications/s2i-minimal-notebook:2025.2"
CODESERVER_IMAGE="image-registry.openshift-image-registry.svc:5000/redhat-ods-applications/code-server-notebook:2025.2"

################################################################################
# Helper Functions
################################################################################

print_header() {
    echo -e "\n${CYAN}========================================${NC}"
    echo -e "${CYAN}$1${NC}"
    echo -e "${CYAN}========================================${NC}\n"
}

print_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

print_error() {
    echo -e "${RED}✗ $1${NC}"
}

print_warning() {
    echo -e "${YELLOW}⚠ $1${NC}"
}

print_info() {
    echo -e "${BLUE}ℹ $1${NC}"
}

################################################################################
# Step 1: Pre-flight Checks
################################################################################

preflight_checks() {
    print_header "Pre-flight Checks"
    
    # Check if oc command is available
    if ! command -v oc &> /dev/null; then
        print_error "oc command not found. Please install OpenShift CLI."
        exit 1
    fi
    
    # Check if logged in to cluster
    if ! oc whoami &> /dev/null; then
        print_error "Not logged into OpenShift cluster. Please run 'oc login' first."
        exit 1
    fi
    
    print_success "Connected to cluster: $(oc whoami --show-server)"
    print_info "Logged in as: $(oc whoami)"
    
    # Check for RHOAI operator
    print_info "Checking for RHOAI operator..."
    
    OPERATOR_NAME=""
    if oc get csv -n redhat-ods-operator 2>/dev/null | grep -q "rhods-operator"; then
        OPERATOR_NAME="rhods-operator"
        OPERATOR_NAMESPACE="redhat-ods-operator"
    elif oc get csv -n openshift-operators 2>/dev/null | grep -q "opendatahub-operator"; then
        OPERATOR_NAME="opendatahub-operator"
        OPERATOR_NAMESPACE="openshift-operators"
    else
        print_error "RHOAI/ODH operator not found. Please install the operator first."
        exit 1
    fi
    
    print_success "Found operator: $OPERATOR_NAME in namespace: $OPERATOR_NAMESPACE"
    
    # Get operator version
    OPERATOR_VERSION=$(oc get csv -n $OPERATOR_NAMESPACE -o jsonpath='{.items[?(@.metadata.name contains "'$OPERATOR_NAME'")].spec.version}' 2>/dev/null || echo "Unknown")
    print_info "Operator Version: $OPERATOR_VERSION"
    
    # Check namespace exists
    if ! oc get namespace $NAMESPACE &> /dev/null; then
        print_error "Namespace '$NAMESPACE' does not exist!"
        exit 1
    fi
    
    print_success "Namespace '$NAMESPACE' exists"
    
    # Warn about stopping notebooks
    print_warning "IMPORTANT: Ensure all notebooks are STOPPED before migration!"
    echo ""
}

################################################################################
# Step 2: Migrate Existing Notebooks (In-Place Update)
################################################################################

migrate_notebook() {
    local name=$1
    
    print_info "Migrating notebook: $name"
    
    # Check if notebook exists
    if ! oc get notebook $name -n $NAMESPACE &> /dev/null; then
        print_warning "Notebook '$name' not found, skipping..."
        return
    fi
    
    # Check if notebook has OAuth sidecar container
    local container_count=$(oc get notebook $name -n $NAMESPACE -o jsonpath='{.spec.template.spec.containers}' | jq '. | length' 2>/dev/null || echo "1")
    
    # Build patch operations
    local patch='['
    
    # Check if inject-auth already exists, use replace instead of add
    local has_inject_auth=$(oc get notebook $name -n $NAMESPACE -o jsonpath='{.metadata.annotations.notebooks\.opendatahub\.io/inject-auth}' 2>/dev/null || echo "")
    if [ -n "$has_inject_auth" ]; then
        patch+='{"op":"replace","path":"/metadata/annotations/notebooks.opendatahub.io~1inject-auth","value":"true"}'
    else
        patch+='{"op":"add","path":"/metadata/annotations/notebooks.opendatahub.io~1inject-auth","value":"true"}'
    fi
    
    # Check if inject-oauth annotation exists before removing
    if oc get notebook $name -n $NAMESPACE -o jsonpath='{.metadata.annotations.notebooks\.opendatahub\.io/inject-oauth}' 2>/dev/null | grep -q "true"; then
        patch+=',{"op":"remove","path":"/metadata/annotations/notebooks.opendatahub.io~1inject-oauth"}'
    fi
    
    # Check if oauth-logout-url annotation exists before removing
    local has_logout_url=$(oc get notebook $name -n $NAMESPACE -o jsonpath='{.metadata.annotations.notebooks\.opendatahub\.io/oauth-logout-url}' 2>/dev/null || echo "")
    if [ -n "$has_logout_url" ]; then
        patch+=',{"op":"remove","path":"/metadata/annotations/notebooks.opendatahub.io~1oauth-logout-url"}'
    fi
    
    # Remove OAuth sidecar container if it exists (container at index 1)
    if [ "$container_count" -gt 1 ]; then
        patch+=',{"op":"remove","path":"/spec/template/spec/containers/1"}'
    fi
    
    # Remove legacy finalizers if they exist
    local finalizer_count=$(oc get notebook $name -n $NAMESPACE -o jsonpath='{.metadata.finalizers}' | jq '. | length' 2>/dev/null || echo "0")
    if [ "$finalizer_count" -gt 0 ]; then
        # Remove old finalizers one by one (in reverse order to avoid index shifting)
        for ((i=$finalizer_count-1; i>=0; i--)); do
            local finalizer=$(oc get notebook $name -n $NAMESPACE -o jsonpath="{.metadata.finalizers[$i]}")
            if [[ "$finalizer" == *"oauth"* ]] || [[ "$finalizer" == "notebook.opendatahub.io/finalizer" ]]; then
                patch+=',{"op":"remove","path":"/metadata/finalizers/'$i'"}'
                break
            fi
        done
    fi
    
    patch+=']'
    
    # Apply the patch
    if oc patch notebook $name -n $NAMESPACE --type='json' -p="$patch" 2>&1; then
        print_success "Migrated notebook: $name"
    else
        print_error "Failed to migrate notebook: $name"
    fi
}

migrate_existing_notebooks() {
    print_header "Migrating Existing Notebooks (In-Place Update)"
    
    print_info "Applying RHOAI 3.x authentication pattern to existing notebooks..."
    echo ""
    
    migrate_notebook "$JUPYTER_NAME"
    migrate_notebook "$CODESERVER_NAME"
    migrate_notebook "$RSTUDIO_NAME"
    
    echo ""
    print_success "Migration of existing notebooks complete"
    echo ""
}

################################################################################
# Step 3: Create PVCs for New Notebooks
################################################################################

create_pvc() {
    local pvc_name=$1
    local namespace=$2
    
    # Check if PVC already exists
    if oc get pvc $pvc_name -n $namespace &> /dev/null; then
        print_warning "PVC already exists: $pvc_name"
        return
    fi
    
    print_info "Creating PVC: $pvc_name"
    
    cat <<EOF | oc apply -f -
kind: PersistentVolumeClaim
apiVersion: v1
metadata:
  name: $pvc_name
  namespace: $namespace
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: $PVC_SIZE
  storageClassName: $STORAGE_CLASS
  volumeMode: Filesystem
EOF
    
    print_success "PVC created: $pvc_name"
}

create_new_pvcs() {
    print_header "Creating PVCs for New Notebooks"
    
    create_pvc "${JUPYTER_NEW_NAME}-storage" "$NAMESPACE"
    create_pvc "${CODESERVER_NEW_NAME}-storage" "$NAMESPACE"
    
    echo ""
}

################################################################################
# Step 4: Create New Notebooks with RHOAI 3.x Configuration
################################################################################

create_new_jupyter_notebook() {
    print_header "Creating New Jupyter Notebook (3.x Config)"
    
    print_info "Applying new Jupyter notebook CR with inject-auth..."
    
    cat <<EOF | oc apply -f -
apiVersion: kubeflow.org/v1
kind: Notebook
metadata:
  annotations:
    opendatahub.io/image-display-name: 'Jupyter | Minimal | CPU | Python 3.12'
    openshift.io/description: 'Jupyter notebook with RHOAI 3.x configuration'
    openshift.io/display-name: $JUPYTER_NEW_NAME
    notebooks.opendatahub.io/last-image-selection: 's2i-minimal-notebook:2025.2'
    opendatahub.io/username: migration-test-user
    notebooks.opendatahub.io/inject-auth: 'true'
  name: $JUPYTER_NEW_NAME
  namespace: $NAMESPACE
  labels:
    app: $JUPYTER_NEW_NAME
    opendatahub.io/dashboard: 'true'
    opendatahub.io/odh-managed: 'true'
spec:
  template:
    spec:
      containers:
        - name: $JUPYTER_NEW_NAME
          image: $JUPYTER_IMAGE
          imagePullPolicy: Always
          workingDir: /opt/app-root/src
          env:
            - name: NOTEBOOK_ARGS
              value: |
                --ServerApp.port=8888
                --ServerApp.token=''
                --ServerApp.password=''
                --ServerApp.base_url=/notebook/$NAMESPACE/$JUPYTER_NEW_NAME
                --ServerApp.quit_button=False
            - name: JUPYTER_IMAGE
              value: $JUPYTER_IMAGE
          ports:
            - containerPort: 8888
              name: notebook-port
              protocol: TCP
          resources:
            limits:
              cpu: '2'
              memory: 4Gi
            requests:
              cpu: '1'
              memory: 2Gi
          readinessProbe:
            httpGet:
              path: /notebook/$NAMESPACE/$JUPYTER_NEW_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /notebook/$NAMESPACE/$JUPYTER_NEW_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          volumeMounts:
            - mountPath: /opt/app-root/src
              name: ${JUPYTER_NEW_NAME}-storage
            - mountPath: /dev/shm
              name: shm
      serviceAccountName: $JUPYTER_NEW_NAME
      volumes:
        - name: ${JUPYTER_NEW_NAME}-storage
          persistentVolumeClaim:
            claimName: ${JUPYTER_NEW_NAME}-storage
        - name: shm
          emptyDir:
            medium: Memory
EOF
    
    print_success "New Jupyter notebook created: $JUPYTER_NEW_NAME"
    echo ""
}

create_new_codeserver_notebook() {
    print_header "Creating New Code-Server Notebook (3.x Config)"
    
    print_info "Applying new Code-Server notebook CR with inject-auth..."
    
    cat <<EOF | oc apply -f -
apiVersion: kubeflow.org/v1
kind: Notebook
metadata:
  annotations:
    opendatahub.io/image-display-name: 'Code Server | Python 3.12'
    openshift.io/description: 'Code-Server notebook with RHOAI 3.x configuration'
    openshift.io/display-name: $CODESERVER_NEW_NAME
    notebooks.opendatahub.io/last-image-selection: 'code-server-notebook:2025.2'
    opendatahub.io/username: migration-test-user
    notebooks.opendatahub.io/inject-auth: 'true'
  name: $CODESERVER_NEW_NAME
  namespace: $NAMESPACE
  labels:
    app: $CODESERVER_NEW_NAME
    opendatahub.io/dashboard: 'true'
    opendatahub.io/odh-managed: 'true'
spec:
  template:
    spec:
      containers:
        - name: $CODESERVER_NEW_NAME
          image: $CODESERVER_IMAGE
          imagePullPolicy: Always
          workingDir: /opt/app-root/src
          env:
            - name: NOTEBOOK_ARGS
              value: |
                --ServerApp.port=8888
                --ServerApp.token=''
                --ServerApp.password=''
                --ServerApp.base_url=/notebook/$NAMESPACE/$CODESERVER_NEW_NAME
                --ServerApp.quit_button=False
            - name: JUPYTER_IMAGE
              value: $CODESERVER_IMAGE
          ports:
            - containerPort: 8888
              name: notebook-port
              protocol: TCP
          resources:
            limits:
              cpu: '2'
              memory: 4Gi
            requests:
              cpu: '1'
              memory: 2Gi
          readinessProbe:
            httpGet:
              path: /notebook/$NAMESPACE/$CODESERVER_NEW_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /notebook/$NAMESPACE/$CODESERVER_NEW_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          volumeMounts:
            - mountPath: /opt/app-root/src
              name: ${CODESERVER_NEW_NAME}-storage
            - mountPath: /dev/shm
              name: shm
      serviceAccountName: $CODESERVER_NEW_NAME
      volumes:
        - name: ${CODESERVER_NEW_NAME}-storage
          persistentVolumeClaim:
            claimName: ${CODESERVER_NEW_NAME}-storage
        - name: shm
          emptyDir:
            medium: Memory
EOF
    
    print_success "New Code-Server notebook created: $CODESERVER_NEW_NAME"
    echo ""
}

################################################################################
# Step 5: Cleanup Legacy OAuth Resources
################################################################################

cleanup_oauth_clients() {
    print_header "Cleaning Up Legacy OAuth Clients"
    
    print_info "Removing OAuth client resources..."
    echo ""
    
    # Remove OAuth clients for migrated notebooks
    for notebook in "$JUPYTER_NAME" "$CODESERVER_NAME" "$RSTUDIO_NAME"; do
        local oauth_client="${notebook}-${NAMESPACE}-oauth-client"
        if oc get oauthclient $oauth_client &> /dev/null; then
            print_info "Deleting OAuth client: $oauth_client"
            oc delete oauthclient $oauth_client
            print_success "Deleted: $oauth_client"
        else
            print_info "OAuth client not found (may already be deleted): $oauth_client"
        fi
    done
    
    echo ""
    print_success "OAuth cleanup complete"
    echo ""
}

################################################################################
# Step 6: Display Gateway URLs for Accessing Notebooks
################################################################################

get_gateway_url() {
    print_info "Detecting RHOAI Dashboard gateway URL..."
    
    # Try to get the gateway URL
    local gateway_host=""
    
    # Check for Gateway CR in openshift-ingress namespace (RHOAI 3.x)
    if oc get gateway data-science-gateway -n openshift-ingress &> /dev/null; then
        gateway_host=$(oc get gateway data-science-gateway -n openshift-ingress -o jsonpath='{.spec.listeners[0].hostname}')
        if [ -n "$gateway_host" ]; then
            print_success "Found RHOAI 3.x Gateway: $gateway_host"
            echo "https://$gateway_host"
            return
        fi
    fi
    
    # Fallback to routes for RHOAI 2.x or ODH
    if oc get route rhods-dashboard -n redhat-ods-applications &> /dev/null; then
        gateway_host=$(oc get route rhods-dashboard -n redhat-ods-applications -o jsonpath='{.spec.host}')
    elif oc get route odh-dashboard -n opendatahub &> /dev/null; then
        gateway_host=$(oc get route odh-dashboard -n opendatahub -o jsonpath='{.spec.host}')
    fi
    
    if [ -z "$gateway_host" ]; then
        print_warning "Could not detect gateway URL automatically"
        echo "https://<gateway-url>"
    else
        print_success "Found gateway: $gateway_host"
        echo "https://$gateway_host"
    fi
}

display_notebook_urls() {
    print_header "Notebook Access URLs (RHOAI 3.x Gateway)"
    
    local gateway_url=$(get_gateway_url)
    
    echo ""
    print_info "In RHOAI 3.x, notebooks are accessed through the gateway URL:"
    echo -e "${CYAN}Gateway URL: ${NC}${gateway_url}"
    echo ""
    
    print_info "All notebooks in namespace '$NAMESPACE':"
    echo ""
    
    # List all notebooks
    if oc get notebooks -n $NAMESPACE &> /dev/null; then
        oc get notebooks -n $NAMESPACE -o custom-columns=NAME:.metadata.name,READY:.status.readyReplicas,AGE:.metadata.creationTimestamp
        echo ""
        
        # Display notebook paths
        print_info "Notebook access paths (append to gateway URL):"
        echo ""
        
        local notebooks=$(oc get notebooks -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}')
        for nb in $notebooks; do
            # Jupyter notebooks get /lab suffix
            if [[ "$nb" == *"jupyter"* ]]; then
                echo -e "  ${GREEN}$nb:${NC}"
                echo -e "    ${BLUE}${gateway_url}/notebook/$NAMESPACE/$nb/lab${NC}"
            else
                echo -e "  ${GREEN}$nb:${NC}"
                echo -e "    ${BLUE}${gateway_url}/notebook/$NAMESPACE/$nb${NC}"
            fi
            echo ""
        done
    else
        print_warning "No notebooks found in namespace: $NAMESPACE"
    fi
    
    echo ""
    print_info "To check notebook status, run:"
    echo "  oc get notebooks -n $NAMESPACE"
    echo ""
    print_info "To check pod status, run:"
    echo "  oc get pods -n $NAMESPACE"
    echo ""
}

################################################################################
# Step 7: Start Migrated Notebooks (Optional)
################################################################################

start_notebook() {
    local name=$1
    
    print_info "Starting notebook: $name"
    
    # Check if notebook exists
    if ! oc get notebook $name -n $NAMESPACE &> /dev/null; then
        print_warning "Notebook '$name' not found, skipping..."
        return
    fi
    
    # Check if notebook is stopped
    local is_stopped=$(oc get notebook $name -n $NAMESPACE -o jsonpath='{.metadata.annotations.kubeflow-resource-stopped}' 2>/dev/null || echo "")
    
    if [ "$is_stopped" == "true" ]; then
        # Remove the stop annotation to start the notebook
        oc annotate notebook $name -n $NAMESPACE kubeflow-resource-stopped- 2>/dev/null || true
        print_success "Started notebook: $name"
    else
        print_info "Notebook is already running or not stopped: $name"
    fi
}

start_migrated_notebooks() {
    print_header "Starting Migrated Notebooks"
    
    echo -e "${YELLOW}Do you want to start the migrated notebooks now?${NC}"
    echo -e "${YELLOW}(The notebooks were stopped during the upgrade phase)${NC}"
    echo ""
    read -p "Start notebooks? (yes/no): " start_notebooks
    
    if [ "$start_notebooks" != "yes" ]; then
        print_info "Skipping notebook startup"
        print_info "You can start notebooks later from the RHOAI Dashboard or CLI"
        echo ""
        return
    fi
    
    echo ""
    print_info "Removing stop annotations from migrated notebooks..."
    echo ""
    
    start_notebook "$JUPYTER_NAME"
    start_notebook "$CODESERVER_NAME"
    start_notebook "$RSTUDIO_NAME"
    
    echo ""
    print_success "Notebooks started - they will begin launching"
    
    # Wait a moment and show status
    print_info "Waiting for pods to start..."
    sleep 5
    
    print_info "Current pod status:"
    oc get pods -n $NAMESPACE -l app.kubernetes.io/name=notebook 2>/dev/null || oc get pods -n $NAMESPACE
    
    echo ""
}

################################################################################
# Step 8: Verification
################################################################################

verify_migration() {
    print_header "Migration Verification"
    
    print_info "Checking migrated notebooks have inject-auth annotation..."
    echo ""
    
    for notebook in "$JUPYTER_NAME" "$CODESERVER_NAME" "$RSTUDIO_NAME"; do
        if oc get notebook $notebook -n $NAMESPACE &> /dev/null; then
            local has_auth=$(oc get notebook $notebook -n $NAMESPACE -o jsonpath='{.metadata.annotations.notebooks\.opendatahub\.io/inject-auth}' 2>/dev/null || echo "false")
            local has_oauth=$(oc get notebook $notebook -n $NAMESPACE -o jsonpath='{.metadata.annotations.notebooks\.opendatahub\.io/inject-oauth}' 2>/dev/null || echo "")
            
            if [ "$has_auth" == "true" ] && [ -z "$has_oauth" ]; then
                print_success "$notebook: Migrated successfully (inject-auth: true)"
            else
                print_warning "$notebook: Check manually (inject-auth: $has_auth, inject-oauth: $has_oauth)"
            fi
        fi
    done
    
    echo ""
    print_info "Checking new notebooks..."
    echo ""
    
    for notebook in "$JUPYTER_NEW_NAME" "$CODESERVER_NEW_NAME"; do
        if oc get notebook $notebook -n $NAMESPACE &> /dev/null; then
            print_success "$notebook: Created successfully"
        else
            print_warning "$notebook: Not found"
        fi
    done
    
    echo ""
}

################################################################################
# Main Execution
################################################################################

main() {
    echo -e "${RED}${BOLD}################################################################################${NC}"
    echo -e "${RED}${BOLD}# DISCLAIMER: This script is for Red Hat internal use only${NC}"
    echo -e "${RED}${BOLD}################################################################################${NC}"
    echo ""
    
    print_header "RHOAI 2.x to 3.x Migration Script"
    echo -e "${CYAN}This script will:${NC}"
    echo -e "  1. Migrate existing notebooks (Jupyter, Code-Server, RStudio) to 3.x"
    echo -e "  2. Create new 3.x notebooks (Jupyter, Code-Server)"
    echo -e "  3. Clean up legacy OAuth resources"
    echo -e "  4. Optionally start migrated notebooks"
    echo -e "  5. Display gateway URLs for accessing notebooks"
    echo ""
    echo -e "${YELLOW}Target Namespace: ${NC}${CYAN}$NAMESPACE${NC}"
    echo ""
    
    read -p "Press Enter to continue or Ctrl+C to cancel..."
    echo ""
    
    # Execute migration steps
    preflight_checks
    migrate_existing_notebooks
    create_new_pvcs
    create_new_jupyter_notebook
    create_new_codeserver_notebook
    cleanup_oauth_clients
    start_migrated_notebooks
    verify_migration
    display_notebook_urls
    
    print_header "Migration Complete!"
    print_success "All migration steps completed successfully"
    echo ""
    
    # Check if any notebooks are still stopped
    local stopped_count=0
    for nb in "$JUPYTER_NAME" "$CODESERVER_NAME" "$RSTUDIO_NAME"; do
        if oc get notebook $nb -n $NAMESPACE &> /dev/null; then
            local is_stopped=$(oc get notebook $nb -n $NAMESPACE -o jsonpath='{.metadata.annotations.kubeflow-resource-stopped}' 2>/dev/null || echo "")
            if [ "$is_stopped" == "true" ]; then
                stopped_count=$((stopped_count + 1))
            fi
        fi
    done
    
    if [ $stopped_count -gt 0 ]; then
        print_warning "Note: $stopped_count notebook(s) are still stopped"
        print_info "Start them from the RHOAI Dashboard or remove the annotation:"
        echo "  oc annotate notebook <name> -n $NAMESPACE kubeflow-resource-stopped-"
        echo ""
    fi
    
    print_info "Notebooks are accessible through the gateway URL displayed above"
    echo ""
}

# Run main function
main

