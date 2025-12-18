#!/bin/bash

################################################################################
# DISCLAIMER: This script is for Red Hat internal use only
################################################################################

################################################################################
# RHOAI Migration Testing Cleanup Script
# 
# Purpose: Clean up all resources created during RHOAI 2.x to 3.x migration testing
#
# Prerequisites:
#   1. OpenShift CLI (oc) installed and configured
#   2. Logged into OpenShift cluster with appropriate permissions
#
# What this script does:
#   - Deletes all notebook CRs in the test namespace
#   - Deletes all PVCs in the test namespace
#   - Optionally deletes the test namespace
#   - Cleans up OAuth clients if they still exist
################################################################################

set -e  # Exit on error

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# Configuration variables
NAMESPACE="migration-test"

# Notebook names (both 2.x and 3.x)
NOTEBOOKS=(
    "jupyter-notebook"
    "codeserver-notebook"
    "rstudio-notebook"
    "jupyter-notebook-new"
    "codeserver-notebook-new"
)

################################################################################
# Helper Functions
################################################################################

print_header() {
    echo -e "\n${RED}========================================${NC}"
    echo -e "${RED}$1${NC}"
    echo -e "${RED}========================================${NC}\n"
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
    
    # Check if namespace exists
    if ! oc get namespace $NAMESPACE &> /dev/null; then
        print_warning "Namespace '$NAMESPACE' does not exist"
        print_info "Nothing to clean up!"
        exit 0
    fi
    
    print_success "Found namespace: $NAMESPACE"
    echo ""
}

################################################################################
# Step 2: Display Resources to be Deleted
################################################################################

display_resources() {
    print_header "Resources to be Deleted"
    
    echo -e "${RED}WARNING: The following resources will be permanently deleted!${NC}"
    echo ""
    
    # List notebooks
    print_info "Notebooks in namespace '$NAMESPACE':"
    local notebooks=$(oc get notebooks -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    if [ -z "$notebooks" ]; then
        echo "  (none)"
    else
        for nb in $notebooks; do
            echo -e "  ${YELLOW}- $nb${NC}"
        done
    fi
    echo ""
    
    # List PVCs
    print_info "PVCs in namespace '$NAMESPACE':"
    local pvcs=$(oc get pvc -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    if [ -z "$pvcs" ]; then
        echo "  (none)"
    else
        for pvc in $pvcs; do
            local size=$(oc get pvc $pvc -n $NAMESPACE -o jsonpath='{.spec.resources.requests.storage}')
            echo -e "  ${YELLOW}- $pvc ($size)${NC}"
        done
    fi
    echo ""
    
    # List OAuth clients
    print_info "OAuth clients to check for cleanup:"
    for nb in "${NOTEBOOKS[@]}"; do
        local oauth_client="${nb}-${NAMESPACE}-oauth-client"
        if oc get oauthclient $oauth_client &> /dev/null; then
            echo -e "  ${YELLOW}- $oauth_client${NC}"
        fi
    done
    echo ""
    
    # List pods
    print_info "Pods in namespace '$NAMESPACE':"
    local pods=$(oc get pods -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    if [ -z "$pods" ]; then
        echo "  (none)"
    else
        for pod in $pods; do
            echo -e "  ${YELLOW}- $pod${NC}"
        done
    fi
    echo ""
    
    print_warning "Namespace: $NAMESPACE (will be deleted if confirmed)"
    echo ""
}

################################################################################
# Step 3: Confirm Deletion
################################################################################

confirm_deletion() {
    print_header "Confirmation Required"
    
    echo -e "${RED}⚠ ⚠ ⚠  DANGER ZONE  ⚠ ⚠ ⚠${NC}"
    echo ""
    echo -e "${YELLOW}This action will permanently delete:${NC}"
    echo -e "  - All notebooks in namespace '$NAMESPACE'"
    echo -e "  - All PVCs and their data in namespace '$NAMESPACE'"
    echo -e "  - All pods in namespace '$NAMESPACE'"
    echo -e "  - OAuth clients associated with notebooks"
    echo -e "  - The namespace '$NAMESPACE' itself (optional)"
    echo ""
    echo -e "${RED}THIS CANNOT BE UNDONE!${NC}"
    echo ""
    
    read -p "Type 'DELETE' to confirm deletion: " confirm
    
    if [ "$confirm" != "DELETE" ]; then
        print_error "Cleanup cancelled"
        echo ""
        print_info "No resources were deleted"
        exit 0
    fi
    
    echo ""
    print_warning "Proceeding with cleanup..."
    echo ""
}

################################################################################
# Step 4: Delete Notebooks
################################################################################

delete_notebooks() {
    print_header "Deleting Notebooks"
    
    local notebooks=$(oc get notebooks -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    
    if [ -z "$notebooks" ]; then
        print_info "No notebooks found"
        echo ""
        return
    fi
    
    for nb in $notebooks; do
        print_info "Deleting notebook: $nb"
        
        # Remove finalizers first to avoid hanging
        oc patch notebook $nb -n $NAMESPACE --type=json -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
        
        # Delete the notebook
        if oc delete notebook $nb -n $NAMESPACE --timeout=30s 2>/dev/null; then
            print_success "Deleted: $nb"
        else
            print_warning "Failed to delete or already deleted: $nb"
        fi
    done
    
    echo ""
    print_success "All notebooks deleted"
    
    # Wait for pods to terminate
    print_info "Waiting for notebook pods to terminate..."
    sleep 5
    
    local remaining_pods=$(oc get pods -n $NAMESPACE 2>/dev/null | grep -v NAME | wc -l || echo "0")
    if [ "$remaining_pods" -eq 0 ]; then
        print_success "All pods terminated"
    else
        print_warning "Some pods still terminating ($remaining_pods remaining)"
    fi
    
    echo ""
}

################################################################################
# Step 5: Delete OAuth Clients
################################################################################

delete_oauth_clients() {
    print_header "Deleting OAuth Clients"
    
    local found_oauth=false
    
    for nb in "${NOTEBOOKS[@]}"; do
        local oauth_client="${nb}-${NAMESPACE}-oauth-client"
        
        if oc get oauthclient $oauth_client &> /dev/null; then
            print_info "Deleting OAuth client: $oauth_client"
            if oc delete oauthclient $oauth_client 2>/dev/null; then
                print_success "Deleted: $oauth_client"
                found_oauth=true
            else
                print_warning "Failed to delete: $oauth_client"
            fi
        fi
    done
    
    if [ "$found_oauth" = false ]; then
        print_info "No OAuth clients found"
    fi
    
    echo ""
}

################################################################################
# Step 6: Delete PVCs
################################################################################

delete_pvcs() {
    print_header "Deleting PVCs"
    
    local pvcs=$(oc get pvc -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    
    if [ -z "$pvcs" ]; then
        print_info "No PVCs found"
        echo ""
        return
    fi
    
    print_warning "Deleting PVCs will permanently delete all stored data!"
    echo ""
    
    for pvc in $pvcs; do
        print_info "Deleting PVC: $pvc"
        
        # Remove finalizers if any
        oc patch pvc $pvc -n $NAMESPACE --type=json -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
        
        if oc delete pvc $pvc -n $NAMESPACE --timeout=30s 2>/dev/null; then
            print_success "Deleted: $pvc"
        else
            print_warning "Failed to delete or already deleted: $pvc"
        fi
    done
    
    echo ""
    print_success "All PVCs deleted"
    echo ""
}

################################################################################
# Step 7: Delete Other Resources
################################################################################

delete_other_resources() {
    print_header "Deleting Other Resources"
    
    # Delete services
    print_info "Checking for services..."
    local services=$(oc get svc -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    if [ -n "$services" ]; then
        print_info "Deleting services: $services"
        oc delete svc --all -n $NAMESPACE --timeout=30s 2>/dev/null || true
        print_success "Services deleted"
    else
        print_info "No services found"
    fi
    
    # Delete routes
    print_info "Checking for routes..."
    local routes=$(oc get route -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    if [ -n "$routes" ]; then
        print_info "Deleting routes: $routes"
        oc delete route --all -n $NAMESPACE --timeout=30s 2>/dev/null || true
        print_success "Routes deleted"
    else
        print_info "No routes found"
    fi
    
    # Delete service accounts
    print_info "Checking for service accounts..."
    for nb in "${NOTEBOOKS[@]}"; do
        if oc get sa $nb -n $NAMESPACE &> /dev/null; then
            print_info "Deleting service account: $nb"
            oc delete sa $nb -n $NAMESPACE 2>/dev/null || true
        fi
    done
    
    echo ""
    print_success "Other resources cleaned up"
    echo ""
}

################################################################################
# Step 8: Delete Namespace
################################################################################

delete_namespace() {
    print_header "Deleting Namespace"
    
    echo -e "${YELLOW}Do you want to delete the namespace '$NAMESPACE'?${NC}"
    echo -e "${YELLOW}This will remove the namespace and any remaining resources.${NC}"
    echo ""
    read -p "Delete namespace? (yes/no): " confirm_ns
    
    if [ "$confirm_ns" != "yes" ]; then
        print_info "Keeping namespace: $NAMESPACE"
        echo ""
        return
    fi
    
    print_warning "Deleting namespace: $NAMESPACE"
    
    if oc delete namespace $NAMESPACE --timeout=60s 2>/dev/null; then
        print_success "Namespace deleted: $NAMESPACE"
    else
        print_warning "Failed to delete namespace or already deleted"
        
        # Try to force delete if stuck
        print_info "Checking if namespace is stuck in Terminating state..."
        local ns_status=$(oc get namespace $NAMESPACE -o jsonpath='{.status.phase}' 2>/dev/null || echo "NotFound")
        
        if [ "$ns_status" == "Terminating" ]; then
            print_warning "Namespace is stuck in Terminating state"
            print_info "You may need to manually remove finalizers:"
            echo "  oc get namespace $NAMESPACE -o json | jq '.spec.finalizers = []' | oc replace --raw /api/v1/namespaces/$NAMESPACE/finalize -f -"
        fi
    fi
    
    echo ""
}

################################################################################
# Step 9: Verify Cleanup
################################################################################

verify_cleanup() {
    print_header "Verifying Cleanup"
    
    # Check if namespace still exists
    if oc get namespace $NAMESPACE &> /dev/null; then
        print_warning "Namespace still exists: $NAMESPACE"
        
        # Check for remaining resources
        local notebooks=$(oc get notebooks -n $NAMESPACE 2>/dev/null | grep -v NAME | wc -l || echo "0")
        local pvcs=$(oc get pvc -n $NAMESPACE 2>/dev/null | grep -v NAME | wc -l || echo "0")
        local pods=$(oc get pods -n $NAMESPACE 2>/dev/null | grep -v NAME | wc -l || echo "0")
        
        print_info "Remaining resources:"
        echo "  - Notebooks: $notebooks"
        echo "  - PVCs: $pvcs"
        echo "  - Pods: $pods"
        
        if [ "$notebooks" -eq 0 ] && [ "$pvcs" -eq 0 ] && [ "$pods" -eq 0 ]; then
            print_success "All test resources cleaned up (namespace still exists)"
        else
            print_warning "Some resources may still be terminating"
        fi
    else
        print_success "Namespace deleted successfully"
        print_success "All resources cleaned up"
    fi
    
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
    
    print_header "RHOAI Migration Testing Cleanup Script"
    echo -e "${CYAN}This script will clean up all resources created during testing${NC}"
    echo -e "${CYAN}Target namespace: ${YELLOW}$NAMESPACE${NC}"
    echo ""
    
    # Execute cleanup steps
    preflight_checks
    display_resources
    confirm_deletion
    delete_notebooks
    delete_oauth_clients
    delete_pvcs
    delete_other_resources
    delete_namespace
    verify_cleanup
    
    print_header "Cleanup Complete!"
    print_success "All requested resources have been cleaned up"
    echo ""
    print_info "You can now re-run the setup script to start fresh:"
    echo -e "  ${BLUE}./setup-rhoai-2x-notebooks.sh${NC}"
    echo ""
}

# Run main function
main

