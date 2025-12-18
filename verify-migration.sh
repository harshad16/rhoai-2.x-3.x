#!/bin/bash

################################################################################
# DISCLAIMER: This script is for Red Hat internal use only
################################################################################

################################################################################
# RHOAI Migration Verification Script
# 
# Purpose: Verify that notebooks have been successfully migrated from 2.x to 3.x
# This script provides clear PASS/FAIL results for each verification check
#
# Prerequisites:
#   1. OpenShift CLI (oc) installed and configured
#   2. Logged into OpenShift cluster with appropriate permissions
#   3. Migration has been completed
#
# Exit Codes:
#   0 - All checks passed
#   1 - One or more checks failed
################################################################################

set +e  # Don't exit on error, we want to run all checks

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

# Counters for summary
TOTAL_CHECKS=0
PASSED_CHECKS=0
FAILED_CHECKS=0
WARNING_CHECKS=0

################################################################################
# Helper Functions
################################################################################

print_header() {
    echo -e "\n${BOLD}${CYAN}========================================${NC}"
    echo -e "${BOLD}${CYAN}$1${NC}"
    echo -e "${BOLD}${CYAN}========================================${NC}\n"
}

print_section() {
    echo -e "\n${BOLD}${BLUE}--- $1 ---${NC}\n"
}

print_pass() {
    echo -e "${GREEN}✓ PASS${NC}: $1"
    PASSED_CHECKS=$((PASSED_CHECKS + 1))
}

print_fail() {
    echo -e "${RED}✗ FAIL${NC}: $1"
    FAILED_CHECKS=$((FAILED_CHECKS + 1))
}

print_warning() {
    echo -e "${YELLOW}⚠ WARN${NC}: $1"
    WARNING_CHECKS=$((WARNING_CHECKS + 1))
}

print_info() {
    echo -e "${BLUE}ℹ INFO${NC}: $1"
}

################################################################################
# Verification Functions
################################################################################

verify_cluster_connection() {
    print_section "Cluster Connection"
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    
    if ! command -v oc &> /dev/null; then
        print_fail "oc command not found"
        return 1
    fi
    
    if ! oc whoami &> /dev/null; then
        print_fail "Not logged into OpenShift cluster"
        return 1
    fi
    
    print_pass "Connected to cluster: $(oc whoami --show-server)"
    print_info "Logged in as: $(oc whoami)"
    return 0
}

verify_namespace() {
    print_section "Namespace Verification"
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    
    if ! oc get namespace $NAMESPACE &> /dev/null; then
        print_fail "Namespace '$NAMESPACE' does not exist"
        return 1
    fi
    
    print_pass "Namespace '$NAMESPACE' exists"
    return 0
}

verify_rhoai_version() {
    print_section "RHOAI Version Check"
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    
    local operator_namespace=""
    if oc get csv -n redhat-ods-operator 2>/dev/null | grep -q "rhods-operator"; then
        operator_namespace="redhat-ods-operator"
    elif oc get csv -n openshift-operators 2>/dev/null | grep -q "opendatahub-operator"; then
        operator_namespace="openshift-operators"
    else
        print_fail "RHOAI/ODH operator not found"
        return 1
    fi
    
    local csv_version=$(oc get csv -n $operator_namespace -o jsonpath='{.items[?(@.metadata.name contains "rhods-operator")].spec.version}' 2>/dev/null || echo "Unknown")
    print_info "RHOAI Version: $csv_version"
    
    # Check if version starts with 3
    if [[ "$csv_version" == 3.* ]]; then
        print_pass "RHOAI 3.x detected"
        return 0
    else
        print_warning "RHOAI version is not 3.x: $csv_version"
        return 0
    fi
}

verify_gateway() {
    print_section "Gateway Verification"
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    
    if ! oc get gateway data-science-gateway -n openshift-ingress &> /dev/null; then
        print_fail "Gateway CR 'data-science-gateway' not found in openshift-ingress"
        return 1
    fi
    
    local gateway_host=$(oc get gateway data-science-gateway -n openshift-ingress -o jsonpath='{.spec.listeners[0].hostname}' 2>/dev/null || echo "")
    
    if [ -z "$gateway_host" ]; then
        print_fail "Gateway hostname not configured"
        return 1
    fi
    
    print_pass "Gateway exists with hostname: $gateway_host"
    return 0
}

verify_notebook_exists() {
    local notebook_name=$1
    
    if ! oc get notebook $notebook_name -n $NAMESPACE &> /dev/null; then
        print_info "Notebook '$notebook_name' not found (may be optional)"
        return 1
    fi
    
    return 0
}

verify_notebook_authentication() {
    local notebook_name=$1
    
    print_section "Notebook: $notebook_name - Authentication"
    
    if ! verify_notebook_exists "$notebook_name"; then
        return 0
    fi
    
    local check_passed=true
    
    # Check 1: Has inject-auth annotation
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    local has_inject_auth=$(oc get notebook $notebook_name -n $NAMESPACE -o jsonpath='{.metadata.annotations.notebooks\.opendatahub\.io/inject-auth}' 2>/dev/null || echo "")
    if [ "$has_inject_auth" == "true" ]; then
        print_pass "Has 'inject-auth: true' annotation"
    else
        print_fail "Missing or incorrect 'inject-auth' annotation (found: '$has_inject_auth')"
        check_passed=false
    fi
    
    # Check 2: Does NOT have inject-oauth annotation
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    local has_inject_oauth=$(oc get notebook $notebook_name -n $NAMESPACE -o jsonpath='{.metadata.annotations.notebooks\.opendatahub\.io/inject-oauth}' 2>/dev/null || echo "")
    if [ -z "$has_inject_oauth" ]; then
        print_pass "Legacy 'inject-oauth' annotation removed"
    else
        print_fail "Still has legacy 'inject-oauth' annotation: $has_inject_oauth"
        check_passed=false
    fi
    
    # Check 3: Does NOT have oauth-logout-url annotation
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    local has_logout_url=$(oc get notebook $notebook_name -n $NAMESPACE -o jsonpath='{.metadata.annotations.notebooks\.opendatahub\.io/oauth-logout-url}' 2>/dev/null || echo "")
    if [ -z "$has_logout_url" ]; then
        print_pass "Legacy 'oauth-logout-url' annotation removed"
    else
        print_fail "Still has legacy 'oauth-logout-url' annotation"
        check_passed=false
    fi
    
    if $check_passed; then
        return 0
    else
        return 1
    fi
}

verify_notebook_containers() {
    local notebook_name=$1
    
    print_section "Notebook: $notebook_name - Containers"
    
    if ! verify_notebook_exists "$notebook_name"; then
        return 0
    fi
    
    local check_passed=true
    
    # Get container names
    local containers=$(oc get notebook $notebook_name -n $NAMESPACE -o jsonpath='{.spec.template.spec.containers[*].name}' 2>/dev/null || echo "")
    
    # Check 1: Has kube-rbac-proxy container (3.x auth)
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    if echo "$containers" | grep -q "kube-rbac-proxy"; then
        print_pass "Has 'kube-rbac-proxy' sidecar container (RHOAI 3.x)"
    else
        print_fail "Missing 'kube-rbac-proxy' sidecar container"
        check_passed=false
    fi
    
    # Check 2: Does NOT have oauth-proxy container (2.x auth)
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    if echo "$containers" | grep -q "oauth-proxy"; then
        print_fail "Still has legacy 'oauth-proxy' sidecar container (RHOAI 2.x)"
        check_passed=false
    else
        print_pass "Legacy 'oauth-proxy' container removed"
    fi
    
    # Info: Show all containers
    print_info "Containers: $containers"
    
    if $check_passed; then
        return 0
    else
        return 1
    fi
}

verify_notebook_finalizers() {
    local notebook_name=$1
    
    print_section "Notebook: $notebook_name - Finalizers"
    
    if ! verify_notebook_exists "$notebook_name"; then
        return 0
    fi
    
    local check_passed=true
    
    # Get finalizers
    local finalizers=$(oc get notebook $notebook_name -n $NAMESPACE -o jsonpath='{.metadata.finalizers}' | jq -r '.[]' 2>/dev/null || echo "")
    
    # Check: Should have 3.x finalizers, not 2.x OAuth finalizers
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    if echo "$finalizers" | grep -q "notebook-oauth-client-finalizer"; then
        print_fail "Still has legacy OAuth finalizer: notebook-oauth-client-finalizer"
        check_passed=false
    else
        print_pass "Legacy OAuth finalizers removed"
    fi
    
    # Info: Show current finalizers
    if [ -n "$finalizers" ]; then
        print_info "Current finalizers: $(echo $finalizers | tr '\n' ' ')"
    else
        print_info "No finalizers present"
    fi
    
    if $check_passed; then
        return 0
    else
        return 1
    fi
}

verify_notebook_pod_status() {
    local notebook_name=$1
    
    print_section "Notebook: $notebook_name - Pod Status"
    
    if ! verify_notebook_exists "$notebook_name"; then
        return 0
    fi
    
    # Get pod name (statefulset pod)
    local pod_name="${notebook_name}-0"
    
    # Check if pod exists
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    if ! oc get pod $pod_name -n $NAMESPACE &> /dev/null; then
        # Check if notebook is stopped
        local is_stopped=$(oc get notebook $notebook_name -n $NAMESPACE -o jsonpath='{.metadata.annotations.kubeflow-resource-stopped}' 2>/dev/null || echo "")
        if [ "$is_stopped" == "true" ]; then
            print_warning "Notebook is stopped (no pod expected)"
        else
            print_warning "Pod not found (notebook may be starting)"
        fi
        return 0
    fi
    
    # Get pod status
    local pod_phase=$(oc get pod $pod_name -n $NAMESPACE -o jsonpath='{.status.phase}' 2>/dev/null || echo "Unknown")
    local ready=$(oc get pod $pod_name -n $NAMESPACE -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo "Unknown")
    
    if [ "$pod_phase" == "Running" ] && [ "$ready" == "True" ]; then
        print_pass "Pod is running and ready"
    elif [ "$pod_phase" == "Running" ]; then
        print_warning "Pod is running but not ready yet"
    else
        print_warning "Pod status: $pod_phase"
    fi
    
    print_info "Pod phase: $pod_phase, Ready: $ready"
    return 0
}

verify_oauth_client_cleanup() {
    local notebook_name=$1
    
    print_section "Notebook: $notebook_name - OAuth Client Cleanup"
    
    if ! verify_notebook_exists "$notebook_name"; then
        return 0
    fi
    
    TOTAL_CHECKS=$((TOTAL_CHECKS + 1))
    
    local oauth_client="${notebook_name}-${NAMESPACE}-oauth-client"
    
    if oc get oauthclient $oauth_client &> /dev/null; then
        print_fail "Legacy OAuth client still exists: $oauth_client"
        print_info "Clean up with: oc delete oauthclient $oauth_client"
        return 1
    else
        print_pass "Legacy OAuth client removed"
        return 0
    fi
}

verify_all_notebooks() {
    local notebooks=$(oc get notebooks -n $NAMESPACE -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
    
    if [ -z "$notebooks" ]; then
        print_warning "No notebooks found in namespace: $NAMESPACE"
        return 0
    fi
    
    print_info "Found notebooks: $notebooks"
    echo ""
    
    for notebook in $notebooks; do
        verify_notebook_authentication "$notebook"
        verify_notebook_containers "$notebook"
        verify_notebook_finalizers "$notebook"
        verify_oauth_client_cleanup "$notebook"
        verify_notebook_pod_status "$notebook"
    done
}

generate_summary() {
    print_header "Verification Summary"
    
    echo -e "${BOLD}Total Checks: ${NC}$TOTAL_CHECKS"
    echo -e "${GREEN}${BOLD}Passed:       ${NC}$PASSED_CHECKS"
    echo -e "${RED}${BOLD}Failed:       ${NC}$FAILED_CHECKS"
    echo -e "${YELLOW}${BOLD}Warnings:     ${NC}$WARNING_CHECKS"
    echo ""
    
    local success_rate=0
    if [ $TOTAL_CHECKS -gt 0 ]; then
        success_rate=$((PASSED_CHECKS * 100 / TOTAL_CHECKS))
    fi
    
    echo -e "${BOLD}Success Rate: ${NC}$success_rate%"
    echo ""
    
    if [ $FAILED_CHECKS -eq 0 ]; then
        echo -e "${GREEN}${BOLD}════════════════════════════════════════${NC}"
        echo -e "${GREEN}${BOLD}  ✓ OVERALL RESULT: PASS                ${NC}"
        echo -e "${GREEN}${BOLD}════════════════════════════════════════${NC}"
        echo ""
        echo -e "${GREEN}All notebooks have been successfully migrated to RHOAI 3.x!${NC}"
        if [ $WARNING_CHECKS -gt 0 ]; then
            echo -e "${YELLOW}Note: There are $WARNING_CHECKS warning(s) that may need attention.${NC}"
        fi
        return 0
    else
        echo -e "${RED}${BOLD}════════════════════════════════════════${NC}"
        echo -e "${RED}${BOLD}  ✗ OVERALL RESULT: FAIL                ${NC}"
        echo -e "${RED}${BOLD}════════════════════════════════════════${NC}"
        echo ""
        echo -e "${RED}Migration has issues that need to be fixed.${NC}"
        echo -e "${RED}$FAILED_CHECKS check(s) failed.${NC}"
        echo ""
        echo -e "${YELLOW}Recommended actions:${NC}"
        echo -e "  1. Review the failed checks above"
        echo -e "  2. Re-run the migration script: ./migrate-to-rhoai-3x.sh"
        echo -e "  3. Check notebook controller logs if issues persist"
        return 1
    fi
}

################################################################################
# Main Execution
################################################################################

main() {
    echo -e "${RED}${BOLD}################################################################################${NC}"
    echo -e "${RED}${BOLD}# DISCLAIMER: This script is for Red Hat internal use only${NC}"
    echo -e "${RED}${BOLD}################################################################################${NC}"
    echo ""
    
    print_header "RHOAI Migration Verification"
    echo -e "${CYAN}This script verifies that notebooks have been successfully${NC}"
    echo -e "${CYAN}migrated from RHOAI 2.x to 3.x configuration${NC}"
    echo ""
    echo -e "${BLUE}Target Namespace: ${NC}${YELLOW}$NAMESPACE${NC}"
    echo ""
    
    # Run all verification checks
    verify_cluster_connection
    verify_namespace
    verify_rhoai_version
    verify_gateway
    verify_all_notebooks
    
    # Generate summary
    generate_summary
    local exit_code=$?
    
    echo ""
    exit $exit_code
}

# Run main function
main

