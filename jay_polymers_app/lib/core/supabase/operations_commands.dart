import 'supabase_client.dart';

abstract final class OperationsCommands {
  static Future<void> manageStaffAccount({
    required String targetUserId,
    required String action,
    String? newRole,
  }) async {
    await supabase.rpc(
      'manage_staff_account',
      params: {
        'p_target_user_id': targetUserId,
        'p_action': action,
        if (newRole != null) 'p_new_role': newRole,
      },
    );
  }

  static Future<void> revokeStaffInvitation({
    required String invitationId,
  }) async {
    await supabase.rpc(
      'revoke_staff_invitation',
      params: {'p_invitation_id': invitationId},
    );
  }

  static Future<dynamic> inviteStaffMember({
    required String email,
    required String fullName,
    required String role,
    required int expiresHours,
  }) async {
    return await supabase.rpc(
      'invite_staff_member',
      params: {
        'p_email': email,
        'p_full_name': fullName,
        'p_role': role,
        'p_expires_hours': expiresHours,
      },
    );
  }

  static Future<void> reviewLegacyCustomer({
    required String? customerId,
    required String decision,
    required String note,
  }) async {
    await supabase.rpc(
      'review_legacy_customer',
      params: {
        'p_customer_id': customerId,
        'p_decision': decision,
        'p_note': note,
      },
    );
  }

  static Future<void> revokeDealerInvitation({
    required String invitationId,
  }) async {
    await supabase.rpc(
      'revoke_dealer_invitation',
      params: {'p_invitation_id': invitationId},
    );
  }

  static Future<void> revokeDealerMembership({
    required String membershipId,
    required String? reason,
  }) async {
    await supabase.rpc(
      'revoke_dealer_membership',
      params: {'p_membership_id': membershipId, 'p_reason': reason},
    );
  }

  static Future<dynamic> createDealerInvitation({
    required String? customerId,
    required String email,
    required int expiresHours,
  }) async {
    return await supabase.rpc(
      'create_dealer_invitation',
      params: {
        'p_customer_id': customerId,
        'p_email': email,
        'p_expires_hours': expiresHours,
      },
    );
  }

  static Future<String> stageReceipts({
    required String company,
    required int year,
    required String? revision,
    required String coverage,
    required bool complete,
    required List<dynamic> rows,
  }) async {
    return await supabase.rpc(
      'stage_receipts',
      params: {
        'p_company': company,
        'p_year': year,
        'p_revision': revision,
        'p_coverage': coverage,
        'p_complete': complete,
        'p_rows': rows,
      },
    );
  }

  static Future<void> reviewReceipts({
    required String run,
    required String? reason,
  }) async {
    await supabase.rpc(
      'review_receipts',
      params: {'p_run': run, 'p_reason': reason},
    );
  }

  static Future<void> recordManualAllocation({
    required String order,
    required String kind,
    required String? source,
    required int paise,
    required String? original,
    required String? reason,
  }) async {
    await supabase.rpc(
      'record_manual_allocation',
      params: {
        'p_order': order,
        'p_kind': kind,
        'p_source': source,
        'p_paise': paise,
        'p_original': original,
        'p_reason': reason,
      },
    );
  }

  static Future<void> fulfilOrder({
    required String order,
    required int? revision,
    required String action,
    required String? reason,
  }) async {
    await supabase.rpc(
      'fulfil_order',
      params: {
        'p_order': order,
        'p_revision': revision,
        'p_action': action,
        'p_reason': reason,
      },
    );
  }

  static Future<void> acceptInvitationByToken({required String token}) async {
    await supabase.rpc(
      'accept_invitation_by_token',
      params: {'p_token': token},
    );
  }

  static Future<Map<String, dynamic>> updateMyDealerBusinessDetails({
    required String customerId,
    required String gstRegistrationType,
    String? gstin,
    String? stateCode,
    String? address,
    String? phone,
  }) async {
    final res = await supabase.rpc(
      'update_my_dealer_business_details',
      params: {
        'p_customer_id': customerId,
        'p_gst_registration_type': gstRegistrationType,
        'p_gstin': gstin,
        'p_state_code': stateCode,
        'p_address': address,
        'p_phone': phone,
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }
}
