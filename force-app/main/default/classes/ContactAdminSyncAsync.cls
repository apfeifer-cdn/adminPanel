/**
 * Async companion to the Contact trigger. Runs permission set assignment /
 * revocation in a separate transaction to avoid MIXED_DML_OPERATION errors —
 * Contact is a non-setup object, PermissionSetAssignment is a setup object,
 * and the two cannot be DML'd in the same transaction.
 *
 * Runs WITHOUT sharing on purpose. A @future runs as the user whose
 * transaction queued it. When a storefront account admin flips
 * Is_Account_Admin__c from the admin panel, that is a community user, and
 * under sharing a community user cannot see other Users on their Account:
 * the User lookup below came back empty, the job completed having assigned
 * nothing, and only flag changes made by internal users ever took effect.
 * The caller (the Contact trigger) has already decided which Contacts
 * changed; this class only needs to find their Users and sync the set.
 */
public without sharing class ContactAdminSyncAsync {

    @future
    public static void sync(Set<Id> contactIdsToGrant, Set<Id> contactIdsToRevoke) {
        Set<Id> allContacts = new Set<Id>();
        if (contactIdsToGrant != null) allContacts.addAll(contactIdsToGrant);
        if (contactIdsToRevoke != null) allContacts.addAll(contactIdsToRevoke);
        if (allContacts.isEmpty()) return;

        List<PermissionSet> sets = [
            SELECT Id FROM PermissionSet WHERE Name = 'B2B_Account_Admin' LIMIT 1
        ];
        if (sets.isEmpty()) return;
        Id psId = sets[0].Id;

        Map<Id, Id> userByContact = new Map<Id, Id>();
        for (User u : [SELECT Id, ContactId FROM User WHERE ContactId IN :allContacts]) {
            userByContact.put(u.ContactId, u.Id);
        }

        Set<Id> grantUserIds = new Set<Id>();
        if (contactIdsToGrant != null) {
            for (Id cid : contactIdsToGrant) {
                Id uid = userByContact.get(cid);
                if (uid != null) grantUserIds.add(uid);
            }
        }
        Set<Id> revokeUserIds = new Set<Id>();
        if (contactIdsToRevoke != null) {
            for (Id cid : contactIdsToRevoke) {
                Id uid = userByContact.get(cid);
                if (uid != null) revokeUserIds.add(uid);
            }
        }

        if (!grantUserIds.isEmpty()) {
            Set<Id> alreadyAssigned = new Set<Id>();
            for (PermissionSetAssignment existing : [
                SELECT AssigneeId FROM PermissionSetAssignment
                WHERE PermissionSetId = :psId AND AssigneeId IN :grantUserIds
            ]) {
                alreadyAssigned.add(existing.AssigneeId);
            }
            List<PermissionSetAssignment> toInsert = new List<PermissionSetAssignment>();
            for (Id uid : grantUserIds) {
                if (!alreadyAssigned.contains(uid)) {
                    toInsert.add(new PermissionSetAssignment(
                        AssigneeId = uid, PermissionSetId = psId
                    ));
                }
            }
            if (!toInsert.isEmpty()) {
                insert toInsert;
            }
        }

        if (!revokeUserIds.isEmpty()) {
            delete [
                SELECT Id FROM PermissionSetAssignment
                WHERE PermissionSetId = :psId AND AssigneeId IN :revokeUserIds
            ];
        }
    }
}
