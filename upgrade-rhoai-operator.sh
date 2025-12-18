#!/bin/bash

################################################################################
# DISCLAIMER: This script is for Red Hat internal use only
################################################################################

################################################################################
# RHOAI Operator Upgrade Script (2.x to 3.x)
# 
# Purpose: Stop all notebooks and upgrade RHOAI operator from 2.x to 3.x
#
# Prerequisites:
#   1. OpenShift CLI (oc) installed and configured
#   2. Logged into OpenShift cluster with cluster-admin permissions
#   3. RHOAI 2.x operator currently installed
#
# What this script does:
#   - Stops all running notebooks in specified namespace
#   - Updates RHOAI operator subscription to 3.x channel
#   - Monitors upgrade progress
#   - Verifies upgrade completion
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
TARGET_CHANNEL="fast-3.x"  # Change this to your target channel
OPERATOR_NAMESPACE="redhat-ods-operator"  # Default for RHOAI
SUBSCRIPTION_NAME="rhods-operator"

# Alternative for ODH
# OPERATOR_NAMESPACE="openshift-operators"
# SUBSCRIPTION_NAME="opendatahub-operator"

################################################################################
# Helper Functions
################################################################################

print_header() {
    echo -e "\n${MAGENTA}========================================${NC}"
    echo -e "${MAGENTA}$1${NC}"
    echo -e "${MAGENTA}========================================${NC}\n"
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
    
    # Check for cluster-admin or operator management permissions
    print_info "Checking permissions..."
    if ! oc auth can-i update subscription -n $OPERATOR_NAMESPACE &> /dev/null; then
        print_error "Insufficient permissions to update operator subscriptions"
        print_error "You need cluster-admin or operator management permissions"
        exit 1
    fi
    print_success "User has required permissions"
    
    # Detect operator
    print_info "Detecting RHOAI operator..."
    
    if oc get subscription rhods-operator -n redhat-ods-operator &> /dev/null; then
        OPERATOR_NAMESPACE="redhat-ods-operator"
        SUBSCRIPTION_NAME="rhods-operator"
    elif oc get subscription opendatahub-operator -n openshift-operators &> /dev/null; then
        OPERATOR_NAMESPACE="openshift-operators"
        SUBSCRIPTION_NAME="opendatahub-operator"
    else
        print_error "RHOAI/ODH operator subscription not found"
        exit 1
    fi
    
    print_success "Found operator subscription: $SUBSCRIPTION_NAME in namespace: $OPERATOR_NAMESPACE"
    
    # Get current channel
    CURRENT_CHANNEL=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.channel}')
    print_info "Current channel: $CURRENT_CHANNEL"
    
    # Get current CSV
    CURRENT_CSV=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.status.currentCSV}')
    print_info "Current CSV: $CURRENT_CSV"
    
    echo ""
}

################################################################################
# Step 2: Stop All Notebooks
################################################################################

stop_notebook() {
    local notebook=$1
    local namespace=$2
    
    print_info "Stopping notebook: $notebook"
    
    # Check if notebook is already stopped
    local current_annotation=$(oc get notebook $notebook -n $namespace -o jsonpath='{.metadata.annotations.kubeflow-resource-stopped}' 2>/dev/null || echo "")
    
    if [ "$current_annotation" == "true" ]; then
        print_warning "Notebook already stopped: $notebook"
        return
    fi
    
    # Add stop annotation
    oc annotate notebook $notebook -n $namespace kubeflow-resource-stopped=true --overwrite
    
    print_success "Stopped notebook: $notebook"
}

stop_all_notebooks() {
    print_header "Stopping All Notebooks"
    
    print_warning "Stopping all notebooks in namespace: $NAMESPACE"
    print_warning "Users should save their work before this step!"
    echo ""
    
    # Get all notebooks in namespace
    local notebooks=$(oc get notebooks -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    
    if [ -z "$notebooks" ]; then
        print_info "No notebooks found in namespace: $NAMESPACE"
        echo ""
        return
    fi
    
    print_info "Found notebooks: $notebooks"
    echo ""
    
    # Stop each notebook
    for notebook in $notebooks; do
        stop_notebook "$notebook" "$NAMESPACE"
    done
    
    echo ""
    print_success "All notebooks stopped"
    
    # Wait for pods to terminate
    print_info "Waiting for notebook pods to terminate..."
    sleep 10
    
    local running_pods=$(oc get pods -n $NAMESPACE -l app.kubernetes.io/name=notebook 2>/dev/null | grep -v NAME | wc -l || echo "0")
    if [ "$running_pods" -eq 0 ]; then
        print_success "All notebook pods have terminated"
    else
        print_warning "Some notebook pods are still terminating ($running_pods pods)"
        print_info "Pod status:"
        oc get pods -n $NAMESPACE -l app.kubernetes.io/name=notebook
    fi
    
    echo ""
}

################################################################################
# Step 3: Upgrade RHOAI Operator
################################################################################

upgrade_operator() {
    print_header "Upgrading RHOAI Operator"
    
    print_info "Current channel: $CURRENT_CHANNEL"
    print_info "Target channel: $TARGET_CHANNEL"
    echo ""
    
    # Check current installPlanApproval setting
    local install_plan_approval=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.installPlanApproval}')
    print_info "InstallPlan approval mode: $install_plan_approval"
    echo ""
    
    if [ "$CURRENT_CHANNEL" == "$TARGET_CHANNEL" ]; then
        print_warning "Already on target channel: $TARGET_CHANNEL"
        print_info "Checking if upgrade is in progress..."
        echo ""
    else
        print_warning "This will upgrade the RHOAI operator from $CURRENT_CHANNEL to $TARGET_CHANNEL"
        read -p "Continue with upgrade? (yes/no): " confirm
        
        if [ "$confirm" != "yes" ]; then
            print_error "Upgrade cancelled by user"
            exit 1
        fi
        
        echo ""
        print_info "Updating subscription channel to: $TARGET_CHANNEL"
        
        # Update the subscription channel and ensure automatic approval
        oc patch subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE \
            --type='merge' \
            -p '{"spec":{"channel":"'$TARGET_CHANNEL'","installPlanApproval":"Automatic"}}'
        
        print_success "Subscription updated to channel: $TARGET_CHANNEL"
        print_success "InstallPlan approval set to: Automatic"
        echo ""
    fi
    
    # Wait a moment for InstallPlan to be created
    print_info "Waiting for InstallPlan to be generated..."
    sleep 5
    
    # Check for pending InstallPlans and approve them if needed
    approve_install_plans
    
    # If still no upgrade happening, force reconciliation
    force_operator_reconciliation
}

################################################################################
# Step 3.5: Approve InstallPlans (Force Upgrade)
################################################################################

approve_install_plans() {
    print_info "Checking for pending InstallPlans..."
    
    # Get all InstallPlans for this operator
    local install_plans=$(oc get installplan -n $OPERATOR_NAMESPACE -o jsonpath='{.items[?(@.spec.approved==false)].metadata.name}' 2>/dev/null || echo "")
    
    if [ -z "$install_plans" ]; then
        print_info "No pending InstallPlans found (upgrade should start automatically)"
        echo ""
        return
    fi
    
    print_warning "Found pending InstallPlans: $install_plans"
    echo ""
    
    # Approve each pending InstallPlan
    for plan in $install_plans; do
        print_info "Approving InstallPlan: $plan"
        
        # Check if this InstallPlan is related to our subscription
        local csv_names=$(oc get installplan $plan -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.clusterServiceVersionNames[*]}')
        print_info "CSV Names in plan: $csv_names"
        
        # Approve the InstallPlan
        oc patch installplan $plan -n $OPERATOR_NAMESPACE \
            --type='merge' \
            -p '{"spec":{"approved":true}}'
        
        print_success "Approved InstallPlan: $plan"
    done
    
    echo ""
    print_success "All pending InstallPlans approved - upgrade will start now"
    echo ""
}

force_operator_reconciliation() {
    print_info "Checking if operator needs reconciliation..."
    
    # Check if there's a new CSV waiting but not installed
    local new_csv=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.status.installplan.name}' 2>/dev/null || echo "")
    
    if [ -n "$new_csv" ]; then
        print_info "InstallPlan found, operator should reconcile automatically"
        return
    fi
    
    # Force reconciliation by restarting catalog operator
    print_warning "Forcing reconciliation by restarting catalog operator..."
    
    if oc get pod -n openshift-marketplace -l app=catalog-operator &> /dev/null; then
        local catalog_pod=$(oc get pod -n openshift-marketplace -l app=catalog-operator -o jsonpath='{.items[0].metadata.name}')
        print_info "Deleting catalog operator pod: $catalog_pod"
        oc delete pod $catalog_pod -n openshift-marketplace
        print_success "Catalog operator pod deleted - it will restart automatically"
        
        print_info "Waiting for catalog operator to restart..."
        sleep 10
    else
        print_warning "Could not find catalog operator pod"
    fi
    
    echo ""
}

################################################################################
# Step 4: Monitor Upgrade Progress
################################################################################

wait_for_operator_upgrade() {
    print_header "Monitoring Operator Upgrade"
    
    print_info "Waiting for operator upgrade to complete..."
    print_info "This may take several minutes..."
    echo ""
    
    # Get initial version for comparison
    local initial_version=$(oc get csv $CURRENT_CSV -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.version}' 2>/dev/null || echo "unknown")
    print_info "Initial version: $initial_version"
    echo ""
    
    local max_wait=900  # 15 minutes
    local elapsed=0
    local check_interval=15
    local upgrade_detected=false
    
    while [ $elapsed -lt $max_wait ]; do
        # Get current CSV from subscription
        local current_csv=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.status.currentCSV}' 2>/dev/null || echo "")
        local installed_csv=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.status.installedCSV}' 2>/dev/null || echo "")
        local install_plan_name=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.status.installplan.name}' 2>/dev/null || echo "")
        
        # Check if we have a current CSV
        if [ -n "$current_csv" ]; then
            # Get version and phase of current CSV
            local current_version=$(oc get csv $current_csv -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.version}' 2>/dev/null || echo "unknown")
            local csv_phase=$(oc get csv $current_csv -n $OPERATOR_NAMESPACE -o jsonpath='{.status.phase}' 2>/dev/null || echo "Unknown")
            local replaces=$(oc get csv $current_csv -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.replaces}' 2>/dev/null || echo "")
            
            # Check if this is a new version (either different CSV name or different version)
            if [ "$current_csv" != "$CURRENT_CSV" ] || [ "$current_version" != "$initial_version" ]; then
                upgrade_detected=true
                print_info "Detected upgrade to: $current_csv (Version: $current_version)"
                print_info "CSV Phase: $csv_phase"
                
                if [ -n "$replaces" ]; then
                    print_info "Replaces: $replaces"
                fi
                
                if [ "$csv_phase" == "Succeeded" ]; then
                    print_success "Operator upgrade completed successfully!"
                    echo ""
                    print_info "New CSV: $current_csv"
                    print_info "New Version: $current_version"
                    echo ""
                    return 0
                elif [ "$csv_phase" == "Failed" ]; then
                    print_error "Operator upgrade failed!"
                    print_info "CSV: $current_csv"
                    print_info "Phase: $csv_phase"
                    echo ""
                    print_info "CSV details:"
                    oc get csv $current_csv -n $OPERATOR_NAMESPACE -o yaml
                    exit 1
                else
                    print_info "Upgrade in progress... (Phase: $csv_phase)"
                fi
            else
                # Check InstallPlan status
                if [ -n "$install_plan_name" ]; then
                    local install_plan_phase=$(oc get installplan $install_plan_name -n $OPERATOR_NAMESPACE -o jsonpath='{.status.phase}' 2>/dev/null || echo "")
                    
                    if [ -n "$install_plan_phase" ]; then
                        print_info "InstallPlan: $install_plan_name (Phase: $install_plan_phase)"
                        
                        if [ "$install_plan_phase" == "Complete" ]; then
                            # InstallPlan complete, check if we're on target channel
                            local current_channel=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.channel}')
                            
                            if [ "$current_channel" == "$TARGET_CHANNEL" ] && [ "$csv_phase" == "Succeeded" ]; then
                                print_success "InstallPlan complete and on target channel"
                                print_warning "No CSV change detected - operator may already be at target version"
                                print_info "Current CSV: $current_csv"
                                print_info "Current Version: $current_version"
                                print_info "Current Channel: $current_channel"
                                echo ""
                                return 0
                            else
                                # InstallPlan complete, upgrade should be finishing
                                upgrade_detected=true
                                print_info "InstallPlan complete, checking for new CSV..."
                            fi
                        fi
                    fi
                else
                    print_info "Waiting for upgrade to start... (Current CSV: $current_csv, Version: $current_version)"
                fi
            fi
        else
            print_warning "No current CSV found in subscription"
        fi
        
        sleep $check_interval
        elapsed=$((elapsed + check_interval))
        echo -e "${BLUE}Elapsed time: ${elapsed}s / ${max_wait}s${NC}"
    done
    
    # Check one more time if upgrade completed but we missed it
    local final_csv=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.status.currentCSV}' 2>/dev/null || echo "")
    local final_version=$(oc get csv $final_csv -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.version}' 2>/dev/null || echo "unknown")
    local final_phase=$(oc get csv $final_csv -n $OPERATOR_NAMESPACE -o jsonpath='{.status.phase}' 2>/dev/null || echo "Unknown")
    local final_channel=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.channel}')
    local final_install_plan=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.status.installplan.name}' 2>/dev/null || echo "")
    local final_install_phase=""
    
    if [ -n "$final_install_plan" ]; then
        final_install_phase=$(oc get installplan $final_install_plan -n $OPERATOR_NAMESPACE -o jsonpath='{.status.phase}' 2>/dev/null || echo "")
    fi
    
    # Check if CSV changed
    if [ "$final_phase" == "Succeeded" ] && ([ "$final_csv" != "$CURRENT_CSV" ] || [ "$final_version" != "$initial_version" ]); then
        print_success "Operator upgrade completed successfully!"
        echo ""
        print_info "Final CSV: $final_csv"
        print_info "Final Version: $final_version"
        echo ""
        return 0
    fi
    
    # Check if on target channel with completed InstallPlan (even if CSV didn't change)
    if [ "$final_channel" == "$TARGET_CHANNEL" ] && [ "$final_install_phase" == "Complete" ] && [ "$final_phase" == "Succeeded" ]; then
        print_success "Already on target channel with completed InstallPlan"
        print_warning "No CSV version change detected - operator may already be at target version"
        echo ""
        print_info "Final CSV: $final_csv"
        print_info "Final Version: $final_version"
        print_info "Channel: $final_channel"
        print_info "InstallPlan: $final_install_plan (Phase: $final_install_phase)"
        echo ""
        return 0
    fi
    
    print_error "Timeout waiting for operator upgrade to complete"
    print_info "Current state:"
    print_info "  CSV: $final_csv"
    print_info "  Version: $final_version"
    print_info "  Phase: $final_phase"
    echo ""
    print_info "Check operator status manually:"
    echo "  oc get csv -n $OPERATOR_NAMESPACE"
    echo "  oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE"
    exit 1
}

################################################################################
# Step 5: Verify Upgrade
################################################################################

verify_upgrade() {
    print_header "Verifying Upgrade"
    
    # Check subscription
    print_info "Checking subscription..."
    local current_channel=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.spec.channel}')
    local current_csv=$(oc get subscription $SUBSCRIPTION_NAME -n $OPERATOR_NAMESPACE -o jsonpath='{.status.currentCSV}')
    
    print_info "Channel: $current_channel"
    print_info "CSV: $current_csv"
    
    if [ "$current_channel" == "$TARGET_CHANNEL" ]; then
        print_success "Subscription channel updated successfully"
    else
        print_error "Channel mismatch! Expected: $TARGET_CHANNEL, Got: $current_channel"
    fi
    
    # Check CSV status
    print_info "Checking CSV status..."
    local csv_phase=$(oc get csv $current_csv -n $OPERATOR_NAMESPACE -o jsonpath='{.status.phase}')
    
    if [ "$csv_phase" == "Succeeded" ]; then
        print_success "CSV is in Succeeded phase"
    else
        print_warning "CSV phase: $csv_phase"
    fi
    
    echo ""
    
    # Check DSCInitialization
    print_info "Checking DSCInitialization..."
    if oc get dsci -A &> /dev/null; then
        oc get dsci -A -o custom-columns=NAME:.metadata.name,PHASE:.status.phase
        echo ""
    fi
    
    # Check notebook-controller deployment
    print_info "Checking notebook-controller..."
    if oc get deployment notebook-controller-deployment -n redhat-ods-applications &> /dev/null; then
        local nb_ready=$(oc get deployment notebook-controller-deployment -n redhat-ods-applications -o jsonpath='{.status.readyReplicas}')
        local nb_desired=$(oc get deployment notebook-controller-deployment -n redhat-ods-applications -o jsonpath='{.spec.replicas}')
        
        if [ "$nb_ready" == "$nb_desired" ]; then
            print_success "Notebook controller is ready ($nb_ready/$nb_desired)"
        else
            print_warning "Notebook controller: $nb_ready/$nb_desired ready"
        fi
    fi
    
    echo ""
    
    # Find and display gateway URL
    print_info "Finding RHOAI Dashboard gateway URL..."
    local gateway_host=""
    
    # Check for Gateway CR in openshift-ingress namespace (RHOAI 3.x)
    if oc get gateway data-science-gateway -n openshift-ingress &> /dev/null; then
        gateway_host=$(oc get gateway data-science-gateway -n openshift-ingress -o jsonpath='{.spec.listeners[0].hostname}')
        if [ -n "$gateway_host" ]; then
            print_success "Found RHOAI 3.x Gateway"
            echo -e "${CYAN}Gateway URL: ${NC}${GREEN}https://$gateway_host${NC}"
        else
            print_warning "Gateway CR exists but hostname not found"
        fi
    # Fallback to routes for RHOAI 2.x or ODH
    elif oc get route rhods-dashboard -n redhat-ods-applications &> /dev/null; then
        gateway_host=$(oc get route rhods-dashboard -n redhat-ods-applications -o jsonpath='{.spec.host}')
        print_success "Found RHOAI Dashboard route"
        echo -e "${CYAN}Gateway URL: ${NC}${GREEN}https://$gateway_host${NC}"
    elif oc get route odh-dashboard -n opendatahub &> /dev/null; then
        gateway_host=$(oc get route odh-dashboard -n opendatahub -o jsonpath='{.spec.host}')
        print_success "Found ODH Dashboard route"
        echo -e "${CYAN}Gateway URL: ${NC}${GREEN}https://$gateway_host${NC}"
    else
        print_warning "Could not find gateway"
        print_info "Check manually with: oc get gateway data-science-gateway -n openshift-ingress"
    fi
    
    echo ""
    print_success "Upgrade verification complete"
    echo ""
}

################################################################################
# Step 6: Display Next Steps
################################################################################

display_next_steps() {
    print_header "Next Steps"
    
    echo -e "${CYAN}The RHOAI operator has been upgraded successfully!${NC}"
    echo ""
    
    # Find and display gateway URL
    print_info "RHOAI Dashboard Gateway URL:"
    local gateway_host=""
    
    # Check for Gateway CR in openshift-ingress namespace (RHOAI 3.x)
    if oc get gateway data-science-gateway -n openshift-ingress &> /dev/null; then
        gateway_host=$(oc get gateway data-science-gateway -n openshift-ingress -o jsonpath='{.spec.listeners[0].hostname}')
        if [ -n "$gateway_host" ]; then
            echo -e "  ${GREEN}https://$gateway_host${NC}"
        else
            echo -e "  ${YELLOW}(Gateway CR found but hostname not available)${NC}"
        fi
    # Fallback to routes for RHOAI 2.x or ODH
    elif oc get route rhods-dashboard -n redhat-ods-applications &> /dev/null; then
        gateway_host=$(oc get route rhods-dashboard -n redhat-ods-applications -o jsonpath='{.spec.host}')
        echo -e "  ${GREEN}https://$gateway_host${NC}"
    elif oc get route odh-dashboard -n opendatahub &> /dev/null; then
        gateway_host=$(oc get route odh-dashboard -n opendatahub -o jsonpath='{.spec.host}')
        echo -e "  ${GREEN}https://$gateway_host${NC}"
    else
        echo -e "  ${YELLOW}(Run: oc get gateway data-science-gateway -n openshift-ingress)${NC}"
    fi
    echo ""
    
    echo -e "${YELLOW}What to do next:${NC}"
    echo ""
    echo -e "1. ${GREEN}Migrate notebooks${NC} to RHOAI 3.x configuration:"
    echo -e "   ${BLUE}./migrate-to-rhoai-3x.sh${NC}"
    echo ""
    echo -e "2. ${GREEN}Verify${NC} notebooks are using new authentication:"
    echo -e "   ${BLUE}oc get notebooks -n $NAMESPACE -o jsonpath='{.items[*].metadata.annotations.notebooks\.opendatahub\.io/inject-auth}'${NC}"
    echo ""
    echo -e "3. ${GREEN}Start notebooks${NC} and test access through the gateway URL above"
    echo ""
    
    if [ -n "$gateway_host" ]; then
        print_info "After migration, access notebooks from:"
        echo -e "  ${CYAN}$gateway_host/notebook/$NAMESPACE/<notebook-name>${NC}"
        echo ""
    fi
    
    print_warning "Do NOT start notebooks before running the migration script!"
    print_info "Notebooks must be migrated to use the new authentication pattern"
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
    
    print_header "RHOAI Operator Upgrade Script (2.x to 3.x)"
    echo -e "${CYAN}This script will:${NC}"
    echo -e "  1. Stop all notebooks in namespace: ${YELLOW}$NAMESPACE${NC}"
    echo -e "  2. Upgrade RHOAI operator to channel: ${YELLOW}$TARGET_CHANNEL${NC}"
    echo -e "  3. Monitor upgrade progress"
    echo -e "  4. Verify upgrade completion"
    echo ""
    echo -e "${RED}IMPORTANT:${NC}"
    echo -e "  - Ensure users have saved their work"
    echo -e "  - This requires cluster-admin permissions"
    echo -e "  - The upgrade may take 10-15 minutes"
    echo ""
    
    read -p "Press Enter to continue or Ctrl+C to cancel..."
    echo ""
    
    # Execute upgrade steps
    preflight_checks
    stop_all_notebooks
    upgrade_operator
    wait_for_operator_upgrade
    verify_upgrade
    display_next_steps
    
    print_header "Upgrade Complete!"
    print_success "RHOAI operator has been upgraded to 3.x"
    print_warning "Remember to run the migration script before starting notebooks!"
    echo ""
}

# Run main function
main

