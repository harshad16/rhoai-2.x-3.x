#!/bin/bash

################################################################################
# DISCLAIMER: This script is for Red Hat internal use only
################################################################################

################################################################################
# RHOAI 2.x Notebook Setup Script
# 
# Purpose: Create test workbenches for RHOAI 2.x to 3.x migration testing
# This script creates 3 notebooks: Jupyter, Code-Server, and RStudio
#
# Prerequisites:
#   1. OpenShift CLI (oc) installed and configured
#   2. Logged into OpenShift cluster with appropriate permissions
#   3. RHOAI 2.x operator installed
#
# Note: 
#   - Namespace will be created automatically (default: migration-test)
#   - ServiceAccounts are automatically created by the notebook-controller
################################################################################

set -e  # Exit on error

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# Configuration variables
NAMESPACE="migration-test"
STORAGE_CLASS="standard-csi"
PVC_SIZE="5Gi"

# Notebook names
JUPYTER_NAME="jupyter-notebook"
CODESERVER_NAME="codeserver-notebook"
RSTUDIO_NAME="rstudio-notebook"

# Image URLs
JUPYTER_IMAGE="image-registry.openshift-image-registry.svc:5000/redhat-ods-applications/s2i-minimal-notebook:2025.2"
CODESERVER_IMAGE="image-registry.openshift-image-registry.svc:5000/redhat-ods-applications/code-server-notebook:2025.2"
RSTUDIO_IMAGE="image-registry.openshift-image-registry.svc:5000/redhat-ods-applications/rstudio-rhel9:2025.2"

################################################################################
# Helper Functions
################################################################################

print_header() {
    echo -e "\n${BLUE}========================================${NC}"
    echo -e "${BLUE}$1${NC}"
    echo -e "${BLUE}========================================${NC}\n"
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
# Step 1: Check RHOAI Operator Installation and Version
################################################################################

check_rhoai_operator() {
    print_header "Checking RHOAI Operator Installation"
    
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
    
    # Check for RHOAI operator (rhods-operator or opendatahub-operator)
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
    
    # Check DSCInitialization
    if oc get dsci -A &> /dev/null; then
        print_success "DSCInitialization found"
        oc get dsci -A -o custom-columns=NAME:.metadata.name,PHASE:.status.phase
    fi
    
    echo ""
}

################################################################################
# Step 2: Create Namespace
################################################################################

create_namespace() {
    print_header "Creating/Verifying Namespace"
    
    if oc get namespace $NAMESPACE &> /dev/null; then
        print_warning "Namespace '$NAMESPACE' already exists"
    else
        print_info "Creating namespace '$NAMESPACE'..."
        oc create namespace $NAMESPACE
        print_success "Namespace created"
    fi
    
    # Add ODH label to namespace
    print_info "Ensuring ODH dashboard label is set..."
    oc label namespace $NAMESPACE opendatahub.io/dashboard=true --overwrite
    print_success "Namespace labeled for ODH dashboard"
    echo ""
}

################################################################################
# Step 3: Create PVCs for Each Notebook
################################################################################

create_pvc() {
    local pvc_name=$1
    local namespace=$2
    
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

create_all_pvcs() {
    print_header "Creating PVCs for Notebooks"
    
    create_pvc "${JUPYTER_NAME}-storage" "$NAMESPACE"
    create_pvc "${CODESERVER_NAME}-storage" "$NAMESPACE"
    create_pvc "${RSTUDIO_NAME}-storage" "$NAMESPACE"
    
    echo ""
    print_info "Waiting for PVCs to be bound..."
    sleep 5
    oc get pvc -n $NAMESPACE
    echo ""
}

################################################################################
# Step 4: Create Jupyter Notebook
# Note: ServiceAccounts are automatically created by notebook-controller
################################################################################

create_jupyter_notebook() {
    print_header "Creating Jupyter Notebook"
    
    print_info "Applying Jupyter notebook CR..."
    
    cat <<EOF | oc apply -f -
apiVersion: kubeflow.org/v1
kind: Notebook
metadata:
  annotations:
    opendatahub.io/image-display-name: 'Jupyter | Minimal | CPU | Python 3.12'
    openshift.io/description: 'Jupyter notebook for migration testing'
    openshift.io/display-name: $JUPYTER_NAME
    notebooks.opendatahub.io/last-image-selection: 's2i-minimal-notebook:2025.2'
    opendatahub.io/username: migration-test-user
    notebooks.opendatahub.io/inject-oauth: 'true'
  name: $JUPYTER_NAME
  namespace: $NAMESPACE
  labels:
    app: $JUPYTER_NAME
    opendatahub.io/dashboard: 'true'
    opendatahub.io/odh-managed: 'true'
spec:
  template:
    spec:
      containers:
        - name: $JUPYTER_NAME
          image: $JUPYTER_IMAGE
          imagePullPolicy: Always
          workingDir: /opt/app-root/src
          env:
            - name: NOTEBOOK_ARGS
              value: |
                --ServerApp.port=8888
                --ServerApp.token=''
                --ServerApp.password=''
                --ServerApp.base_url=/notebook/$NAMESPACE/$JUPYTER_NAME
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
              path: /notebook/$NAMESPACE/$JUPYTER_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /notebook/$NAMESPACE/$JUPYTER_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          volumeMounts:
            - mountPath: /opt/app-root/src
              name: ${JUPYTER_NAME}-storage
            - mountPath: /dev/shm
              name: shm
      serviceAccountName: $JUPYTER_NAME
      volumes:
        - name: ${JUPYTER_NAME}-storage
          persistentVolumeClaim:
            claimName: ${JUPYTER_NAME}-storage
        - name: shm
          emptyDir:
            medium: Memory
EOF
    
    print_success "Jupyter notebook created: $JUPYTER_NAME"
    echo ""
}

################################################################################
# Step 5: Create Code-Server Notebook
################################################################################

create_codeserver_notebook() {
    print_header "Creating Code-Server Notebook"
    
    print_info "Applying Code-Server notebook CR..."
    
    cat <<EOF | oc apply -f -
apiVersion: kubeflow.org/v1
kind: Notebook
metadata:
  annotations:
    opendatahub.io/image-display-name: 'Code Server | Python 3.12'
    openshift.io/description: 'Code-Server notebook for migration testing'
    openshift.io/display-name: $CODESERVER_NAME
    notebooks.opendatahub.io/last-image-selection: 'code-server-notebook:2025.2'
    opendatahub.io/username: migration-test-user
    notebooks.opendatahub.io/inject-oauth: 'true'
  name: $CODESERVER_NAME
  namespace: $NAMESPACE
  labels:
    app: $CODESERVER_NAME
    opendatahub.io/dashboard: 'true'
    opendatahub.io/odh-managed: 'true'
spec:
  template:
    spec:
      containers:
        - name: $CODESERVER_NAME
          image: $CODESERVER_IMAGE
          imagePullPolicy: Always
          workingDir: /opt/app-root/src
          env:
            - name: NOTEBOOK_ARGS
              value: |
                --ServerApp.port=8888
                --ServerApp.token=''
                --ServerApp.password=''
                --ServerApp.base_url=/notebook/$NAMESPACE/$CODESERVER_NAME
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
              path: /notebook/$NAMESPACE/$CODESERVER_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /notebook/$NAMESPACE/$CODESERVER_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          volumeMounts:
            - mountPath: /opt/app-root/src
              name: ${CODESERVER_NAME}-storage
            - mountPath: /dev/shm
              name: shm
      serviceAccountName: $CODESERVER_NAME
      volumes:
        - name: ${CODESERVER_NAME}-storage
          persistentVolumeClaim:
            claimName: ${CODESERVER_NAME}-storage
        - name: shm
          emptyDir:
            medium: Memory
EOF
    
    print_success "Code-Server notebook created: $CODESERVER_NAME"
    echo ""
}

################################################################################
# Step 6: Create RStudio Notebook
################################################################################

check_rstudio_image() {
    print_info "Checking if RStudio image is available..."
    
    # Check if imagestream exists
    if ! oc get imagestream rstudio-rhel9 -n redhat-ods-applications &> /dev/null; then
        print_warning "RStudio imagestream not found in redhat-ods-applications"
        return 1
    fi
    
    # Check if imagestream has tags with content (from field)
    local has_image_content=$(oc get imagestream rstudio-rhel9 -n redhat-ods-applications -o jsonpath='{.spec.tags[*].from.name}' 2>/dev/null || echo "")
    
    if [ -z "$has_image_content" ]; then
        print_error "RStudio imagestream has no built image!"
        echo ""
        print_warning "RStudio image needs to be built before creating the notebook"
        echo ""
        print_info "To build the RStudio image, run:"
        echo "  oc start-build rstudio-rhel9-build -n redhat-ods-applications"
        echo ""
        print_info "Or check the BuildConfig:"
        echo "  oc get bc -n redhat-ods-applications | grep rstudio"
        echo ""
        print_info "Wait for the build to complete, then run this script again"
        echo ""
        return 1
    fi
    
    # Get tag names for display
    local tags=$(oc get imagestream rstudio-rhel9 -n redhat-ods-applications -o jsonpath='{.spec.tags[*].name}' 2>/dev/null || echo "unknown")
    print_success "RStudio image available with tags: $tags"
    print_info "Image reference: $has_image_content"
    return 0
}

create_rstudio_notebook() {
    print_header "Creating RStudio Notebook"
    
    # Check if RStudio image is available
    if ! check_rstudio_image; then
        print_warning "Skipping RStudio notebook creation"
        print_info "Please build the RStudio image first, then run this script again"
        echo ""
        return
    fi
    
    print_info "Applying RStudio notebook CR..."
    
    cat <<EOF | oc apply -f -
apiVersion: kubeflow.org/v1
kind: Notebook
metadata:
  annotations:
    opendatahub.io/image-display-name: 'RStudio Server | R 4.4'
    openshift.io/description: 'RStudio notebook for migration testing'
    openshift.io/display-name: $RSTUDIO_NAME
    notebooks.opendatahub.io/last-image-selection: 'rstudio-rhel9:2025.2'
    opendatahub.io/username: migration-test-user
    notebooks.opendatahub.io/inject-oauth: 'true'
  name: $RSTUDIO_NAME
  namespace: $NAMESPACE
  labels:
    app: $RSTUDIO_NAME
    opendatahub.io/dashboard: 'true'
    opendatahub.io/odh-managed: 'true'
spec:
  template:
    spec:
      containers:
        - name: $RSTUDIO_NAME
          image: $RSTUDIO_IMAGE
          imagePullPolicy: Always
          workingDir: /opt/app-root/src
          env:
            - name: NOTEBOOK_ARGS
              value: |
                --ServerApp.port=8888
                --ServerApp.token=''
                --ServerApp.password=''
                --ServerApp.base_url=/notebook/$NAMESPACE/$RSTUDIO_NAME
                --ServerApp.quit_button=False
            - name: JUPYTER_IMAGE
              value: $RSTUDIO_IMAGE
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
              path: /notebook/$NAMESPACE/$RSTUDIO_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /notebook/$NAMESPACE/$RSTUDIO_NAME/api
              port: notebook-port
              scheme: HTTP
            failureThreshold: 3
            successThreshold: 1
            initialDelaySeconds: 10
            periodSeconds: 5
          volumeMounts:
            - mountPath: /opt/app-root/src
              name: ${RSTUDIO_NAME}-storage
            - mountPath: /dev/shm
              name: shm
      serviceAccountName: $RSTUDIO_NAME
      volumes:
        - name: ${RSTUDIO_NAME}-storage
          persistentVolumeClaim:
            claimName: ${RSTUDIO_NAME}-storage
        - name: shm
          emptyDir:
            medium: Memory
EOF
    
    print_success "RStudio notebook created: $RSTUDIO_NAME"
    echo ""
}

################################################################################
# Step 7: Wait for Notebooks to be Ready and Display Routes
################################################################################

wait_for_notebooks() {
    print_header "Waiting for Notebooks to be Ready"
    
    print_info "This may take a few minutes as pods are starting up..."
    echo ""
    
    # Wait for notebook pods to exist
    sleep 10
    
    # Check status of notebooks
    print_info "Current notebook status:"
    oc get notebooks -n $NAMESPACE
    echo ""
    
    print_info "Current pod status:"
    oc get pods -n $NAMESPACE
    echo ""
}

display_access_urls() {
    print_header "Notebook Access URLs"
    
    print_info "Fetching route URLs for notebooks..."
    echo ""
    
    # Function to get and display route
    get_route() {
        local name=$1
        local suffix=$2
        local route_url=$(oc get route $name -n $NAMESPACE -o jsonpath='{.spec.host}' 2>/dev/null || echo "Route not found")
        
        if [ "$route_url" != "Route not found" ]; then
            echo -e "${GREEN}$name:${NC}"
            echo -e "  ${BLUE}https://$route_url${suffix}${NC}"
            echo ""
        else
            echo -e "${YELLOW}$name: Route not yet available${NC}"
            echo ""
        fi
    }
    
    # Give routes some time to be created
    sleep 5
    
    # Jupyter gets /lab suffix, others don't
    get_route "$JUPYTER_NAME" "/notebook/$NAMESPACE/$JUPYTER_NAME/lab"
    get_route "$CODESERVER_NAME" ""
    
    # Only show RStudio if it exists
    if oc get notebook "$RSTUDIO_NAME" -n $NAMESPACE &> /dev/null; then
        get_route "$RSTUDIO_NAME" ""
    else
        print_warning "RStudio notebook was not created (image not available)"
    fi
    
    print_info "To check notebook status, run:"
    echo "  oc get notebooks -n $NAMESPACE"
    echo ""
    print_info "To check pod status, run:"
    echo "  oc get pods -n $NAMESPACE"
    echo ""
    print_info "To view logs of a notebook, run:"
    echo "  oc logs -n $NAMESPACE <pod-name>"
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
    
    print_header "RHOAI 2.x Notebook Setup Script"
    echo -e "${BLUE}This script will create test notebooks for migration testing:${NC}"
    echo -e "  1. Jupyter Notebook"
    echo -e "  2. Code-Server Notebook"
    echo -e "  3. RStudio Notebook (if image is available)"
    echo ""
    echo -e "${BLUE}Target Namespace: ${NC}${YELLOW}$NAMESPACE${NC}"
    echo -e "${BLUE}Note: Namespace will be created if it doesn't exist${NC}"
    echo ""
    echo -e "${YELLOW}Note: RStudio requires the image to be built first${NC}"
    echo -e "${YELLOW}      If not available, RStudio notebook will be skipped${NC}"
    echo ""
    
    # Execute setup steps
    check_rhoai_operator
    create_namespace
    create_all_pvcs
    create_jupyter_notebook
    create_codeserver_notebook
    create_rstudio_notebook
    wait_for_notebooks
    display_access_urls
    
    print_header "Setup Complete!"
    
    # Count created notebooks
    local created_count=0
    for nb in "$JUPYTER_NAME" "$CODESERVER_NAME" "$RSTUDIO_NAME"; do
        if oc get notebook "$nb" -n $NAMESPACE &> /dev/null; then
            created_count=$((created_count + 1))
        fi
    done
    
    print_success "$created_count notebook(s) have been created successfully"
    
    # Check if RStudio was skipped
    if ! oc get notebook "$RSTUDIO_NAME" -n $NAMESPACE &> /dev/null; then
        print_warning "Note: RStudio notebook was not created (image not available)"
        print_info "Build the RStudio image with: oc start-build rstudio-rhel9-build -n redhat-ods-applications"
    fi
    
    echo ""
    print_warning "Note: It may take a few minutes for notebooks to fully start up"
    print_info "You can access the notebooks using the URLs displayed above"
    echo ""
}

# Run main function
main

