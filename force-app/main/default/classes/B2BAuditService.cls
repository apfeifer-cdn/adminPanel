/**
 * Writes Admin_Audit__c entries for actions performed in the B2B Account Admin panel.
 *
 * All writes go through @future so the audit insert (non-setup DML) never
 * trips MIXED_DML_OPERATION when the calling service is also doing setup DML
 * (User activation) in the same transaction.
 *
 * Runs without sharing because the running admin user may not have edit
 * access on Admin_Audit__c via implicit sharing; the B2B_Account_Admin
 * permission set grants CRUD on the object.
 */
public without sharing class B2BAuditService {

    public static final String ACTION_CREATE_CONTACT           = 'CREATE_CONTACT';
    public static final String ACTION_INVITE_USER              = 'INVITE_USER';
    public static final String ACTION_CANCEL_INVITE            = 'CANCEL_INVITE';
    public static final String ACTION_UPDATE_EMAIL             = 'UPDATE_EMAIL';
    public static final String ACTION_DEACTIVATE_USER          = 'DEACTIVATE_USER';
    public static final String ACTION_REACTIVATE_USER          = 'REACTIVATE_USER';
    public static final String ACTION_RESET_PASSWORD           = 'RESET_PASSWORD';
    public static final String ACTION_GRANT_ADMIN              = 'GRANT_ADMIN';
    public static final String ACTION_REVOKE_ADMIN             = 'REVOKE_ADMIN';
    public static final String ACTION_GRANT_PURCHASE           = 'GRANT_PURCHASE';
    public static final String ACTION_REVOKE_PURCHASE          = 'REVOKE_PURCHASE';
    public static final String ACTION_GRANT_ORDER_VISIBILITY   = 'GRANT_ORDER_VISIBILITY';
    public static final String ACTION_REVOKE_ORDER_VISIBILITY  = 'REVOKE_ORDER_VISIBILITY';
    public static final String ACTION_GRANT_FINANCIAL          = 'GRANT_FINANCIAL';
    public static final String ACTION_REVOKE_FINANCIAL         = 'REVOKE_FINANCIAL';
    public static final String ACTION_GRANT_FLAG               = 'GRANT_FLAG';
    public static final String ACTION_REVOKE_FLAG              = 'REVOKE_FLAG';

    // Legacy action codes. No longer written by the panel (users are now
    // provisioned by the org's ContactTrigger and invites are not resent from
    // here), but existing Admin_Audit__c rows carry them and org-side code
    // (B2BAdminActivityController) still maps them to labels.
    public static final String ACTION_CREATE_USER              = 'CREATE_USER';
    public static final String ACTION_RESEND_INVITE            = 'RESEND_INVITE';

    /** Tests set this to exercise the @future path, which Test.isRunningTest() otherwise bypasses. */
    @TestVisible private static Boolean forceAsyncInTests = false;

    public static void log(
        Id accountId,
        Id targetContactId,
        Id targetUserId,
        String action,
        String details
    ) {
        // If we're already inside a @future/queueable context, insert inline —
        // we can't chain another @future and the transaction isn't mixing
        // audit DML with anything else.
        Boolean inline = System.isFuture() || System.isQueueable() || System.isBatch()
            || (Test.isRunningTest() && !forceAsyncInTests);
        if (inline) {
            insertRow(accountId, targetContactId, targetUserId, action, details);
        } else {
            logAsync(accountId, targetContactId, targetUserId, action, details);
        }
    }

    @future
    private static void logAsync(Id accountId, Id targetContactId, Id targetUserId, String action, String details) {
        try {
            insertRow(accountId, targetContactId, targetUserId, action, details);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'B2BAuditService async write failed: ' + e.getMessage());
        }
    }

    private static void insertRow(Id accountId, Id targetContactId, Id targetUserId, String action, String details) {
        insert new Admin_Audit__c(
            Account__c        = accountId,
            Actor__c          = UserInfo.getUserId(),
            Target_Contact__c = targetContactId,
            Target_User__c    = targetUserId,
            Action__c         = action,
            Details__c        = details
        );
    }
}
