/**
 * AuraEnabled entry points for the B2B Account Admin panel LWCs.
 *
 * Every method enforces:
 *   1. Caller is an Account Admin (Is_Account_Admin__c on their Contact).
 *   2. Any target Contact/User belongs to the caller's Account.
 *   3. Any Contact field name supplied by the client is the right type and
 *      the caller can read/edit it (validated in B2BAccountAdminService).
 *
 * The Contact field API names and status values are Experience Builder
 * properties on the b2bAccountUsers component and travel with each call. They
 * are flattened into individual String parameters because LWR's Apex bridge
 * doesn't reliably deserialize nested Apex wrapper classes from JS objects.
 *
 * driCompanyValue (this site's Associated_DRI_Companies__c value, CDN or DDT)
 * is a Builder property too, sent only by Add user and Invite.
 *
 * Server is the security gate; UI visibility is advisory only.
 */
public with sharing class B2BAccountAdminController {

    @AuraEnabled(cacheable=true)
    public static Boolean isCallerAdmin() {
        return B2BAccountAdminService.isCallerAccountAdmin();
    }

    @AuraEnabled
    public static List<B2BAccountAdminService.UserRow> listAccountUsers(
        String adminField,
        String purchaseField,
        String allOrdersField,
        String financialField,
        String statusField,
        String approvedValue,
        String revokedValue
    ) {
        Id accountId = requireAdmin();
        try {
            return B2BAccountAdminService.listAccountUsers(
                accountId,
                config(adminField, purchaseField, allOrdersField, financialField, statusField, approvedValue, revokedValue)
            );
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static Id createContact(
        String firstName,
        String lastName,
        String email,
        String adminField,
        String purchaseField,
        String allOrdersField,
        String financialField,
        String statusField,
        String approvedValue,
        String revokedValue,
        Boolean grantAdmin,
        Boolean grantPurchase,
        Boolean grantAllOrders,
        Boolean grantFinancial,
        String driCompanyValue
    ) {
        Id accountId = requireAdmin();
        B2BAccountAdminService.CreateContactPayload payload = new B2BAccountAdminService.CreateContactPayload();
        payload.firstName      = firstName;
        payload.lastName       = lastName;
        payload.email          = email;
        payload.grantAdmin     = grantAdmin;
        payload.grantPurchase  = grantPurchase;
        payload.grantAllOrders = grantAllOrders;
        payload.grantFinancial = grantFinancial;
        B2BAccountAdminService.FieldConfig cfg =
            config(adminField, purchaseField, allOrdersField, financialField, statusField, approvedValue, revokedValue);
        cfg.driCompanyValue = driCompanyValue;
        try {
            return B2BAccountAdminService.createContact(accountId, payload, cfg);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static void inviteExistingContact(
        Id targetContactId,
        String adminField,
        String purchaseField,
        String allOrdersField,
        String financialField,
        String statusField,
        String approvedValue,
        String revokedValue,
        String driCompanyValue
    ) {
        Id accountId = requireAdmin();
        B2BAccountAdminService.FieldConfig cfg =
            config(adminField, purchaseField, allOrdersField, financialField, statusField, approvedValue, revokedValue);
        cfg.driCompanyValue = driCompanyValue;
        try {
            B2BAccountAdminService.assertTargetOnCallerAccount(accountId, targetContactId);
            B2BAccountAdminService.inviteExistingContact(accountId, targetContactId, cfg);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static void cancelInvite(
        Id targetContactId,
        String adminField,
        String purchaseField,
        String allOrdersField,
        String financialField,
        String statusField,
        String approvedValue,
        String revokedValue
    ) {
        Id accountId = requireAdmin();
        try {
            B2BAccountAdminService.assertTargetOnCallerAccount(accountId, targetContactId);
            B2BAccountAdminService.cancelInvite(
                accountId, targetContactId,
                config(adminField, purchaseField, allOrdersField, financialField, statusField, approvedValue, revokedValue)
            );
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * Flips one checkbox on the target Contact. toggleKey is one of
     * B2BAccountAdminService.TOGGLE_* and only affects the audit action label.
     */
    @AuraEnabled
    public static void setContactFlag(Id targetContactId, String fieldApiName, Boolean value, String toggleKey) {
        Id accountId = requireAdmin();
        try {
            B2BAccountAdminService.assertTargetOnCallerAccount(accountId, targetContactId);
            B2BAccountAdminService.setContactFlag(accountId, targetContactId, fieldApiName, value, toggleKey);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static void setContactEmail(Id targetContactId, String email) {
        Id accountId = requireAdmin();
        try {
            B2BAccountAdminService.assertTargetOnCallerAccount(accountId, targetContactId);
            B2BAccountAdminService.setContactEmail(accountId, targetContactId, email);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static void deactivateUser(
        Id targetUserId,
        String adminField,
        String purchaseField,
        String allOrdersField,
        String financialField,
        String statusField,
        String approvedValue,
        String revokedValue
    ) {
        Id accountId = requireAdmin();
        try {
            B2BAccountAdminService.assertTargetUserOnCallerAccount(accountId, targetUserId);
            B2BAccountAdminService.deactivateUser(
                accountId, targetUserId,
                config(adminField, purchaseField, allOrdersField, financialField, statusField, approvedValue, revokedValue)
            );
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static void reactivateUser(
        Id targetUserId,
        String adminField,
        String purchaseField,
        String allOrdersField,
        String financialField,
        String statusField,
        String approvedValue,
        String revokedValue
    ) {
        Id accountId = requireAdmin();
        try {
            B2BAccountAdminService.assertTargetUserOnCallerAccount(accountId, targetUserId);
            B2BAccountAdminService.reactivateUser(
                accountId, targetUserId,
                config(adminField, purchaseField, allOrdersField, financialField, statusField, approvedValue, revokedValue)
            );
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static void triggerPasswordReset(Id targetUserId) {
        Id accountId = requireAdmin();
        try {
            B2BAccountAdminService.assertTargetUserOnCallerAccount(accountId, targetUserId);
            B2BAccountAdminService.resetUserPassword(accountId, targetUserId);
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled(cacheable=true)
    public static List<Admin_Audit__c> getAuditLog() {
        Id accountId = requireAdmin();
        return B2BAccountAdminService.getAuditLog(accountId);
    }

    private static Id requireAdmin() {
        if (!B2BAccountAdminService.isCallerAccountAdmin()) {
            throw new AuraHandledException('Unauthorized');
        }
        return B2BAccountAdminService.getCallerAccountId();
    }

    private static B2BAccountAdminService.FieldConfig config(
        String adminField, String purchaseField, String allOrdersField,
        String financialField, String statusField, String approvedValue, String revokedValue
    ) {
        B2BAccountAdminService.FieldConfig cfg = new B2BAccountAdminService.FieldConfig();
        cfg.adminField     = adminField;
        cfg.purchaseField  = purchaseField;
        cfg.allOrdersField = allOrdersField;
        cfg.financialField = financialField;
        cfg.statusField    = statusField;
        cfg.approvedValue  = approvedValue;
        cfg.revokedValue   = revokedValue;
        return cfg;
    }
}
