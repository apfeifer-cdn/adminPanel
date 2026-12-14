/**
 * Keeps the Account_Financial_Status (viewer) permission set in sync with the
 * Contact flags that govern who may see financials, for any Contact whose User
 * exists:
 *
 *   Is_Finance_User__c (or Is_Account_Admin__c) -> Account_Financial_Status
 *
 * Admins get the viewer set too so they can read the financial figures; their
 * admin capabilities (managing access) come from the B2B_Account_Admin set,
 * which ContactAdminSyncAsync already keeps in sync with Is_Account_Admin__c.
 *
 * Runs @future because the triggering DML is on Contact (a non-setup object)
 * and PermissionSetAssignment is a setup object — the two can't be DML'd in the
 * same transaction (MIXED_DML_OPERATION). Because @future runs after the
 * triggering transaction commits, re-reading the flags and the Contact->User
 * link here also covers new-user provisioning, where the User is created in the
 * same transaction that set the flags.
 *
 * Only ever touches Account_Financial_Status, so it never disturbs unrelated
 * assignments.
 *
 * Runs WITHOUT sharing for the same reason as ContactAdminSyncAsync: queued
 * from a community admin's transaction, a sharing-enforced User lookup
 * returns nothing and the job silently assigns nothing.
 */
public without sharing class FinancialAccessSyncAsync {
    @TestVisible private static final String PS_STATUS = 'Account_Financial_Status';

    @future
    public static void sync(Set<Id> contactIds) {
        if (contactIds == null || contactIds.isEmpty()) {
            return;
        }

        // Desired state, re-read post-commit (see class header).
        Map<Id, Contact> contacts = new Map<Id, Contact>([
            SELECT Id, Is_Finance_User__c, Is_Account_Admin__c
            FROM Contact
            WHERE Id IN :contactIds
        ]);

        Map<Id, Id> userByContact = new Map<Id, Id>();
        for (User u : [SELECT Id, ContactId FROM User WHERE ContactId IN :contactIds]) {
            userByContact.put(u.ContactId, u.Id);
        }
        if (userByContact.isEmpty()) {
            return;
        }

        List<PermissionSet> sets = [
            SELECT Id FROM PermissionSet WHERE Name = :PS_STATUS LIMIT 1
        ];
        if (sets.isEmpty()) {
            return;
        }
        Id statusPsId = sets[0].Id;

        // Who should hold the viewer set, and which users are in scope.
        Set<Id> shouldHave      = new Set<Id>();
        Set<Id> affectedUserIds = new Set<Id>();
        for (Id contactId : contacts.keySet()) {
            Id userId = userByContact.get(contactId);
            if (userId == null) {
                continue;
            }
            affectedUserIds.add(userId);
            Contact c = contacts.get(contactId);
            if (c.Is_Finance_User__c == true || c.Is_Account_Admin__c == true) {
                shouldHave.add(userId);
            }
        }
        if (affectedUserIds.isEmpty()) {
            return;
        }

        Set<Id> alreadyHave = new Set<Id>();
        for (PermissionSetAssignment psa : [
            SELECT AssigneeId FROM PermissionSetAssignment
            WHERE PermissionSetId = :statusPsId AND AssigneeId IN :affectedUserIds
        ]) {
            alreadyHave.add(psa.AssigneeId);
        }

        // Grant what's desired but missing.
        List<PermissionSetAssignment> toInsert = new List<PermissionSetAssignment>();
        for (Id userId : shouldHave) {
            if (!alreadyHave.contains(userId)) {
                toInsert.add(new PermissionSetAssignment(
                    AssigneeId = userId, PermissionSetId = statusPsId
                ));
            }
        }
        if (!toInsert.isEmpty()) {
            insert toInsert;
        }

        // Revoke from users in scope who no longer qualify.
        Set<Id> revokeUserIds = new Set<Id>();
        for (Id userId : affectedUserIds) {
            if (!shouldHave.contains(userId) && alreadyHave.contains(userId)) {
                revokeUserIds.add(userId);
            }
        }
        if (!revokeUserIds.isEmpty()) {
            delete [
                SELECT Id FROM PermissionSetAssignment
                WHERE PermissionSetId = :statusPsId AND AssigneeId IN :revokeUserIds
            ];
        }
    }
}
