/**
 * Keeps permission sets in sync with the Contact flags that govern them:
 *   Is_Account_Admin__c                          -> B2B_Account_Admin
 *                                                   (ContactAdminSyncAsync)
 *   Is_Finance_User__c (or Is_Account_Admin__c)  -> Account_Financial_Status
 *                                                   (FinancialAccessSyncAsync)
 *
 * The actual permission-set DML runs in @future methods because Contact is a
 * non-setup object and PermissionSetAssignment is a setup object — they can't
 * be DML'd in the same transaction.
 */
trigger ContactAdminSync on Contact (after insert, after update) {

    Set<Id> needsGrant       = new Set<Id>();
    Set<Id> needsRevoke      = new Set<Id>();
    Set<Id> financialChanged = new Set<Id>();

    for (Contact c : Trigger.new) {
        Contact prior = Trigger.isUpdate ? Trigger.oldMap.get(c.Id) : null;
        Boolean wasAdmin   = prior != null && prior.Is_Account_Admin__c == true;
        Boolean isAdmin    = c.Is_Account_Admin__c == true;
        Boolean wasFinance = prior != null && prior.Is_Finance_User__c == true;
        Boolean isFinance  = c.Is_Finance_User__c == true;

        if (isAdmin && !wasAdmin) {
            needsGrant.add(c.Id);
        } else if (!isAdmin && wasAdmin) {
            needsRevoke.add(c.Id);
        }

        // The financial sets follow both flags (admins can also view), so
        // re-sync whenever either changes. On insert prior is null, so a flag
        // already set counts as a change.
        if (isAdmin != wasAdmin || isFinance != wasFinance) {
            financialChanged.add(c.Id);
        }
    }

    if (!needsGrant.isEmpty() || !needsRevoke.isEmpty()) {
        ContactAdminSyncAsync.sync(needsGrant, needsRevoke);
    }
    if (!financialChanged.isEmpty()) {
        FinancialAccessSyncAsync.sync(financialChanged);
    }
}