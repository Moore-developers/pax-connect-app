import Foundation
import PaxClient

/// 唯一产品错误文案入口；不呈现原始配置或上游错误。
public enum ProductErrorPresentation {
  public static func display(_ error: any Error) -> String { display(error, context: .chinese) }
  public static func message(_ error: ProductError) -> String { message(error, context: .chinese) }
  public static func display(_ error: any Error, context: PresentationContext) -> String {
    if let product = error as? ProductError { return message(product, context: context) }
    if let client = error as? ClientError { return message(client, context: context) }
    if let local = error as? any LocalizedError {
      return local.errorDescription ?? context.text("error.operation_incomplete")
    }
    return context.text("error.generic")
  }
  public static func message(_ error: ProductError, context: PresentationContext)
    -> String
  {
    let detail = baseMessage(error, context: context)
    return error.messageParams.contains("external_tun_stopped")
      ? context.text("error.external_tun_stopped", ["detail": detail]) : detail
  }
  private static func baseMessage(_ error: ProductError, context: PresentationContext) -> String {
    if let security = networkSecurityMessage(error, context: context) { return security }
    if let path = currentPathError(error, context: context) { return path }
    return switch error.code {
    case "history_converting": context.text("error.history_converting")
    case "history_building": context.text("error.history_building")
    case "history_expired": context.text("error.history_expired")
    case "history_cursor_expired", "history_cleared": context.text("error.history_cursor_expired")
    case "history_query_busy": context.text("error.history_query_busy")
    case "history_capacity_reached": context.text("error.history_capacity_reached")
    case "settings_conflict": context.text("error.settings_conflict")
    case "traffic_alerts_conflict": context.text("error.settings_conflict")
    case "traffic_alerts_invalid": context.text("alerts.invalid")
    case "traffic_alerts_unavailable", "traffic_alerts_storage_failed",
      "traffic_alerts_save_failed":
      context.text("alerts.backend_error")
    case "operation_expired": context.text("error.operation_expired")
    case "invalid_filter": context.text("error.invalid_filter")

    case "chain_invalid": context.text("error.chain_invalid")
    case "chain_name_invalid": context.text("error.chain_name_invalid")
    case "chain_udp_required": context.text("error.chain_udp_required")
    case "chain_edit_required": context.text("error.chain_edit_required")
    case "route_referenced", "subscription_referenced": context.text("error.route_referenced")
    case "subscription_match_ambiguous": context.text("error.subscription_match_ambiguous")
    case "history_cursor_stale": context.text("error.history_cursor_stale")
    case "routing_library_invalid": context.text("error.routing_library_invalid")
    case "routing_revision_conflict": context.text("error.routing_revision_conflict")
    case "routing_route_unavailable": context.text("error.routing_route_unavailable")
    case "routing_application_unavailable": context.text("error.routing_application_unavailable")
    case "routing_processes_unavailable": context.text("error.routing_processes_unavailable")
    case "routing_source_invalid": context.text("error.routing_source_invalid")
    case "routing_update_unavailable", "routing_update_failed":
      context.text("error.routing_update_unavailable")
    case "routing_recovery_required": context.text("error.routing_recovery_required")
    case "routing_save_failed": context.text("error.routing_save_failed")
    case "routing_library_unavailable": context.text("error.routing_library_unavailable")
    case "routing_rules_unavailable": context.text("error.routing_rules_unavailable")
    case "icon_cache_unavailable": context.text("error.icon_cache_unavailable")
    case "history_store_failed": context.text("error.history_store_failed")
    case "usage_sample_failed": context.text("error.usage_sample_failed")
    case "usage_store_failed": context.text("error.usage_store_failed")
    case "history_unavailable", "usage_unavailable": context.text("error.history_unavailable")
    case "latency_samples_incomplete": context.text("error.latency_samples_incomplete")
    case "exit_rate_limited": context.text("error.exit_rate_limited")
    case "exit_provider_auth_required": context.text("error.exit_provider_auth_required")
    case "exit_queue_full": context.text("error.exit_queue_full")
    case "exit_queue_timeout": context.text("error.exit_queue_timeout")
    case "exit_services_unavailable": context.text("error.exit_services_unavailable")
    case "exit_location_unavailable": context.text("error.exit_location_unavailable")
    case "catalog_stale": context.text("error.catalog_stale")
    case "group_invalid": context.text("error.group_invalid")
    case "group_name_invalid": context.text("error.group_name_invalid")
    case "group_member_invalid": context.text("error.group_member_invalid")
    case "group_limit": context.text("error.group_limit")

    case "operation_busy": context.text("error.operation_busy")
    case "route_in_use": context.text("error.route_in_use")
    case "route_stale", "preview_stale": context.text("error.route_stale")
    case "route_not_selected": context.text("error.route_not_selected")
    case "route_not_hidden": context.text("error.route_not_hidden")
    case "unsupported_field": context.text("error.unsupported_field")
    case "request_conflict": context.text("error.request_conflict")
    case "request_invalid": context.text("error.request_invalid")
    case "route_invalid": context.text("error.route_invalid")
    case "preview_owner_mismatch": context.text("error.preview_owner_mismatch")
    case "empty_import_selection": context.text("error.empty_import_selection")
    case "invalid_link", "invalid_port", "invalid_vmess", "conflicting_parameter":
      context.text("error.invalid_link")
    case "unsupported_protocol": context.text("error.unsupported_protocol")
    case "unsupported_transport": context.text("error.unsupported_transport")
    case "invalid_base64": context.text("error.invalid_base64")
    case "import_too_large": context.text("error.import_too_large")
    case "preview_expired": context.text("error.preview_expired")
    case "preview_limit": context.text("error.preview_limit")
    case "invalid_preview_item": context.text("error.invalid_preview_item")
    case "catalog_limit": context.text("error.catalog_limit")
    case "exit_unavailable": context.text("error.exit_unavailable")
    case "exit_query_failed": context.text("error.exit_query_failed")
    case "test_unavailable": context.text("error.test_unavailable")
    case "route_test_failed": context.text("error.route_test_failed")
    case "test_batch_invalid": context.text("error.test_batch_invalid")
    case "test_batch_partial": context.text("error.test_batch_partial")
    case "physical_network_unavailable": context.text("error.physical_network_unavailable")
    case "cf_ip_invalid": context.text("error.cf_ip_invalid")
    case "cf_cache_invalid": context.text("error.cf_cache_invalid")
    case "cf_cache_save_failed": context.text("error.cf_cache_save_failed")
    case "cf_tcp_unreachable": context.text("error.cf_tcp_unreachable")
    case "cf_task_busy": context.text("error.cf_task_busy")
    case "cf_monitor_stopping": context.text("error.cf_monitor_stopping")
    case "cf_candidate_limit": context.text("error.cf_candidate_limit")
    case "cf_retest_required": context.text("error.cf_retest_required")
    case "subscription_duplicate": context.text("error.subscription_duplicate")
    case "subscription_replacement_incomplete":
      context.text("error.subscription_replacement_incomplete")
    case "subscription_saved_route_unavailable":
      context.text("error.subscription_saved_route_unavailable")
    case "subscription_invalid": context.text("error.subscription_invalid")
    case "cf_unavailable": context.text("error.cf_unavailable")
    case "measurement_preferences_invalid": context.text("error.measurement_preferences_invalid")
    case "measurement_preferences_stale": context.text("error.measurement_preferences_stale")
    case "measurement_preferences_save_failed":
      context.text("error.measurement_preferences_save_failed")
    case "assessment_unavailable": context.text("error.assessment_unavailable")
    case "assessment_unstable": context.text("error.assessment_unstable")
    case "subscription_not_found": context.text("error.subscription_not_found")
    case "subscription_stale": context.text("error.subscription_stale")
    case "subscription_unavailable": context.text("error.subscription_unavailable")
    case "catalog_recovery_required": context.text("error.catalog_recovery_required")
    case "route_prepare_failed": context.text("error.route_prepare_failed")
    case "route_prepare_timeout": context.text("error.route_prepare_timeout")
    case "route_commit_failed": context.text("error.route_commit_failed")
    case "runtime_switch_unavailable": context.text("error.runtime_switch_unavailable")
    case "retired_generation_limit": context.text("error.retired_generation_limit")
    case "route_connections_pending": context.text("error.route_connections_pending")
    case "network_changed": context.text("error.network_changed")
    case "subscription_format_unsupported": context.text("error.subscription_format_unsupported")
    case "subscription_provider_unsupported":
      context.text("error.subscription_provider_unsupported")
    case "exit_dns_failed": context.text("error.exit_dns_failed")
    case "exit_tls_failed": context.text("error.exit_tls_failed")
    case "exit_timeout": context.text("error.exit_timeout")
    case "exit_http_failed": context.text("error.exit_http_failed")
    case "exit_response_invalid": context.text("error.exit_response_invalid")
    case "unsupported_protocol_anytls": context.text("error.unsupported_protocol_anytls")
    case "unsupported_transport_xhttp": context.text("error.unsupported_transport_xhttp")
    case "download_failed": context.text("error.download_failed")
    case "download_incomplete": context.text("error.download_incomplete")
    case "download_busy": context.text("error.download_busy")
    case "measurement_store_uncertain": context.text("error.measurement_store_uncertain")
    case "measurement_store_failed": context.text("error.measurement_store_failed")
    case "subscription_in_use": context.text("error.subscription_in_use")
    case "empty_import": context.text("error.empty_import")
    case "fetch_forbidden": context.text("error.fetch_forbidden")
    case "fetch_dns_failed": context.text("error.fetch_dns_failed")
    case "fetch_dns_poisoned": context.text("error.fetch_dns_poisoned")
    case "fetch_tls_failed": context.text("error.fetch_tls_failed")
    case "fetch_timeout": context.text("error.fetch_timeout")
    case "fetch_http_failed": context.text("error.fetch_http_failed")
    case "fetch_connection_failed": context.text("error.fetch_connection_failed")
    case "fetch_failed": context.text("error.fetch_failed")
    case "fetch_scheme_unsupported": context.text("error.fetch_scheme_unsupported")
    case "fetch_target_disallowed": context.text("error.fetch_target_disallowed")
    case "fetch_redirect_limit": context.text("error.fetch_redirect_limit")
    case "fetch_too_large": context.text("error.fetch_too_large")
    case "fetch_url_invalid": context.text("error.fetch_url_invalid")
    case "runtime_switch_pending": context.text("error.runtime_switch_pending")
    case "catalog_invalid": context.text("error.catalog_invalid")
    case "profile_invalid": context.text("error.profile_invalid")
    case "config_invalid": context.text("error.config_invalid")
    case "tun_conflict": context.text("error.tun_conflict")
    case "pax_cleanup_pending": context.text("error.pax_cleanup_pending")
    case "runtime_observation_unavailable": context.text("error.runtime_observation_unavailable")
    case "network_recovering": context.text("error.network_recovering")
    case "tun_releasing": context.text("error.tun_releasing")
    case "system_proxy_taken_over": context.text("error.system_proxy_taken_over")
    case "system_proxy_observation_unavailable":
      context.text("error.system_proxy_observation_unavailable")
    case "system_proxy_mutation_pending": context.text("error.system_proxy_mutation_pending")
    case "system_proxy_write_failed": context.text("error.system_proxy_write_failed")
    case "mixed_port_in_use":
      portInUseMessage(
        port: error.messageParams.first, owner: error.messageParams.dropFirst().first,
        context: context)
    case "mixed_unavailable": context.text("error.mixed_unavailable")
    case "mixed_probe_failed": context.text("error.mixed_probe_failed")
    case "tun_taken_over": context.text("error.tun_taken_over")
    case "external_tun_active": context.text("error.external_tun_active")
    case "tun_owner_unsupported": context.text("error.tun_owner_unsupported")
    case "tun_owner_changed": context.text("error.tun_owner_changed")
    case "tun_owner_unavailable": context.text("error.tun_owner_unavailable")
    case "tun_stop_failed": context.text("error.tun_stop_failed")
    case "tun_stop_timeout": context.text("error.tun_stop_timeout")
    case "tun_release_timeout": context.text("error.tun_release_timeout")
    case "tun_conflict_other":
      if let owner = error.messageParams.first, !owner.isEmpty {
        error.messageParams.dropFirst().first == "network_extension"
          ? context.text("error.tun_conflict_vpn", ["owner": owner])
          : context.text("error.tun_conflict_app", ["owner": owner])
      } else {
        context.text("error.tun_conflict_unknown")
      }
    case "pax_tun_stale": context.text("error.pax_tun_stale")
    case "ipv6_unavailable": context.text("error.ipv6_unavailable")
    case "network_observation_unavailable": context.text("error.network_observation_unavailable")
    case "proxy_unreachable": context.text("error.proxy_unreachable")
    case "test_runtime_failed": context.text("error.test_runtime_failed")
    case "test_target_invalid": context.text("error.test_target_invalid")
    case "route_test_timeout": context.text("error.route_test_timeout")
    case "latency_timeout": context.text("error.latency_timeout")
    case "node_dns_failed": context.text("error.node_dns_failed")
    case "node_connection_refused": context.text("error.node_connection_refused")
    case "node_connection_reset": context.text("error.node_connection_reset")
    case "node_network_unreachable": context.text("error.node_network_unreachable")
    case "node_connection_timeout": context.text("error.node_connection_timeout")
    case "node_connection_closed": context.text("error.node_connection_closed")
    case "node_connection_failed": context.text("error.node_connection_failed")
    case "proxy_authentication_failed": context.text("error.proxy_authentication_failed")
    case "proxy_target_rejected": context.text("error.proxy_target_rejected")
    case "node_ws_handshake_failed":
      wsHandshakeMessage(status: error.messageParams.first, context: context)
    case "target_dns_failed": context.text("error.target_dns_failed")
    case "target_tls_failed": context.text("error.target_tls_failed")
    case "target_http_failed":
      context.text(
        "error.target_http_failed",
        ["status": error.messageParams.first ?? context.text("error.http_failed_status")])
    case "target_connection_refused": context.text("error.target_connection_refused")
    case "target_connection_reset": context.text("error.target_connection_reset")
    case "target_network_unreachable": context.text("error.target_network_unreachable")
    case "target_connection_timeout": context.text("error.target_connection_timeout")
    case "target_connection_closed": context.text("error.target_connection_closed")
    case "download_body_interrupted": context.text("error.download_body_interrupted")
    case "target_connection_failed": context.text("error.target_connection_failed")
    case "tun_start_failed": context.text("error.tun_start_failed")
    case "core_required": context.text("error.core_required")
    case "proxy_toggle_timeout": context.text("error.proxy_toggle_timeout")
    case "core_identity_mismatch": context.text("error.core_identity_mismatch")
    case "core_selection_unknown": context.text("error.core_selection_unknown")
    case "core_power_failed": context.text("error.core_power_failed")
    case "core_unavailable": context.text("error.core_unavailable")
    case "core_profile_start_failed":
      switch error.messageParams.first {
      case "address_in_use":
        portInUseMessage(
          port: error.messageParams.dropFirst().first,
          owner: error.messageParams.dropFirst(2).first,
          context: context)
      case "route_conflict":
        if let owner = error.messageParams.dropFirst().first, !owner.isEmpty {
          error.messageParams.dropFirst(2).first == "network_extension"
            ? context.text("error.tun_conflict_vpn", ["owner": owner])
            : context.text("error.tun_conflict_app", ["owner": owner])
        } else {
          context.text("error.route_conflict")
        }
      case "permission_denied": context.text("error.permission_denied")
      case "resource_unavailable": context.text("error.resource_unavailable")
      case "configuration_rejected": context.text("error.configuration_rejected")
      default: context.text("error.core_start_unknown")
      }
    case "protection_unverified": context.text("error.protection_unverified")
    case "service_privileges_required": context.text("error.service_privileges_required")
    case "subscription_proxy_unavailable": context.text("error.subscription_proxy_unavailable")
    case "subscription_refresh_busy": context.text("error.subscription_refresh_busy")
    case "route_selection_failed": context.text("error.route_selection_failed")
    case "operation_cancelled": context.text("error.operation_cancelled")
    case "download_timeout": context.text("error.download_timeout")
    case "tun_missing": context.text("error.tun_missing")
    case "route_lost": context.text("error.route_lost")
    case "health_check_pending": context.text("error.health_check_pending")
    case "dns_unprotected": context.text("error.dns_unprotected")
    case "stop_failed": context.text("error.stop_failed")
    default: context.text("error.proxy_incomplete")
    }
  }
  private static func portInUseMessage(port: String?, owner: String?, context: PresentationContext)
    -> String
  {
    let resolvedPort = port.flatMap { $0.isEmpty ? nil : $0 } ?? "17890"
    if let owner, !owner.isEmpty {
      return context.text("error.address_in_use_owner", ["owner": owner, "port": resolvedPort])
    }
    return context.text("error.address_in_use", ["port": resolvedPort])
  }
}
