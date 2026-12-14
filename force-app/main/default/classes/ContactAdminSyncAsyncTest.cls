/**
 * Tests for ContactAdminSyncAsync: granting and revoking B2B_Account_Admin for
 * the Users behind a set of Contacts.
 *
 * Contacts are created with Is_Account_Admin__c = false and never have the
 * flag changed, so the org's Contact trigger has no reason to queue its own
 * sync and the only job that runs is the one each test calls.
 *
 * Tests that need a community User or the permission set skip (return early)
 * when the org can't provide them, matching the rest of the suite.
 */
@IsTest
private class ContactAdminSyncAsyncTest {

    private static final String PS_NAME = B2BAccountAdminTestUtils.PERMSET_ACCOUNT_ADMIN;

    private static Boolean permSetExists() {
        return ![SELECT Id FROM PermissionSet WHERE Name = :PS_NAME LIMIT 1].isEmpty();
    }

    private static Integer assignments(Id userId) {
        return [
            SELECT COUNT() FROM PermissionSetAssignment
            WHERE AssigneeId = :userId AND PermissionSet.Name = :PS_NAME
        ];
    }

    private static Integer allAssignments() {
        return [SELECT COUNT() FROM PermissionSetAssignment WHERE PermissionSet.Name = :PS_NAME];
    }

    /** A Contact on the Account with a community User, or null when the org can't create one. */
    private static User buyer(Id accountId, String firstName, String lastName, String suffix) {
        Contact c = B2BAccountAdminTestUtils.newContact(accountId, firstName, lastName, false);
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            u = B2BAccountAdminTestUtils.newCommunityUser(c.Id, suffix);
        }
        return u;
    }

    /** Gives the User the set up front; a no-op when org automation already did. */
    private static void preAssign(Id userId) {
        if (assignments(userId) > 0) return;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            B2BAccountAdminTestUtils.assignPermSet(userId, PS_NAME);
        }
    }

    @IsTest
    static void null_and_empty_inputs_do_nothing() {
        Integer before = allAssignments();
        Test.startTest();
        ContactAdminSyncAsync.sync(null, null);
        ContactAdminSyncAsync.sync(new Set<Id>(), new Set<Id>());
        Test.stopTest();
        System.assertEquals(before, allAssignments(), 'No assignments should change');
    }

    @IsTest
    static void contacts_without_users_change_nothing() {
        Account a = B2BAccountAdminTestUtils.newAccount('No Users Co');
        Contact grantC  = B2BAccountAdminTestUtils.newContact(a.Id, 'Gina', 'NoLogin', false);
        Contact revokeC = B2BAccountAdminTestUtils.newContact(a.Id, 'Rex', 'NoLogin', false);
        Integer before = allAssignments();

        Test.startTest();
        ContactAdminSyncAsync.sync(new Set<Id>{ grantC.Id }, new Set<Id>{ revokeC.Id });
        Test.stopTest();

        System.assertEquals(before, allAssignments(), 'Contacts with no User have nothing to sync');
    }

    @IsTest
    static void grant_assigns_permission_set() {
        if (!permSetExists()) return;
        Account a = B2BAccountAdminTestUtils.newAccount('Grant Co');
        User u = buyer(a.Id, 'Gail', 'Grant', 'cas1');
        if (u == null) return;
        System.assertEquals(0, assignments(u.Id));

        Test.startTest();
        ContactAdminSyncAsync.sync(new Set<Id>{ u.ContactId }, null);
        Test.stopTest();

        System.assertEquals(1, assignments(u.Id), 'User should now hold the admin permission set');
    }

    @IsTest
    static void grant_is_idempotent_when_already_assigned() {
        if (!permSetExists()) return;
        Account a = B2BAccountAdminTestUtils.newAccount('Idempotent Co');
        User u = buyer(a.Id, 'Ida', 'Already', 'cas2');
        if (u == null) return;
        preAssign(u.Id);

        Test.startTest();
        ContactAdminSyncAsync.sync(new Set<Id>{ u.ContactId }, new Set<Id>());
        Test.stopTest();

        System.assertEquals(1, assignments(u.Id), 'Existing assignment must not be duplicated');
    }

    @IsTest
    static void revoke_removes_permission_set() {
        if (!permSetExists()) return;
        Account a = B2BAccountAdminTestUtils.newAccount('Revoke Co');
        User u = buyer(a.Id, 'Ray', 'Revoke', 'cas3');
        if (u == null) return;
        preAssign(u.Id);
        System.assertEquals(1, assignments(u.Id));

        Test.startTest();
        ContactAdminSyncAsync.sync(null, new Set<Id>{ u.ContactId });
        Test.stopTest();

        System.assertEquals(0, assignments(u.Id), 'Admin permission set should be removed');
    }

    @IsTest
    static void grant_and_revoke_in_one_call() {
        if (!permSetExists()) return;
        Account a = B2BAccountAdminTestUtils.newAccount('Both Co');
        User granted = buyer(a.Id, 'Gus', 'Both', 'cas4');
        User revoked = buyer(a.Id, 'Rhea', 'Both', 'cas5');
        if (granted == null || revoked == null) return;
        preAssign(revoked.Id);

        Test.startTest();
        ContactAdminSyncAsync.sync(
            new Set<Id>{ granted.ContactId },
            new Set<Id>{ revoked.ContactId }
        );
        Test.stopTest();

        System.assertEquals(1, assignments(granted.Id), 'Granted user should hold the set');
        System.assertEquals(0, assignments(revoked.Id), 'Revoked user should not hold the set');
    }
}
