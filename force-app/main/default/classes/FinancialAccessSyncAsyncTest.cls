/**
 * Tests for FinancialAccessSyncAsync: Account_Financial_Status follows
 * Is_Finance_User__c / Is_Account_Admin__c for Contacts that have a User.
 *
 * The job re-reads the flags when it runs, so the tests set the desired flags
 * on the Contact first and then call sync. Any sync the org's Contact trigger
 * queues for the same Contacts converges on the same state.
 *
 * Tests that need a community User or the permission set skip (return early)
 * when the org can't provide them, matching the rest of the suite.
 */
@IsTest
private class FinancialAccessSyncAsyncTest {

    private static final String PS_NAME = FinancialAccessSyncAsync.PS_STATUS;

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

    private static Contact newContact(Id accountId, String firstName, String lastName,
                                      Boolean isFinance, Boolean isAdmin) {
        Contact c = new Contact(
            AccountId           = accountId,
            FirstName           = firstName,
            LastName            = lastName,
            Email               = (firstName + '.' + lastName + '@example.invalid').toLowerCase(),
            Is_Finance_User__c  = isFinance,
            Is_Account_Admin__c = isAdmin
        );
        return B2BAccountAdminTestUtils.insertContact(c);
    }

    /** A community User for the Contact, or null when the org can't create one. */
    private static User userFor(Id contactId, String suffix) {
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            u = B2BAccountAdminTestUtils.newCommunityUser(contactId, suffix);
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
        FinancialAccessSyncAsync.sync(null);
        FinancialAccessSyncAsync.sync(new Set<Id>());
        Test.stopTest();
        System.assertEquals(before, allAssignments(), 'No assignments should change');
    }

    @IsTest
    static void contacts_without_users_change_nothing() {
        Account a = B2BAccountAdminTestUtils.newAccount('No Users Fin Co');
        Contact c = newContact(a.Id, 'Fiona', 'NoLogin', true, false);
        Integer before = allAssignments();

        Test.startTest();
        FinancialAccessSyncAsync.sync(new Set<Id>{ c.Id });
        Test.stopTest();

        System.assertEquals(before, allAssignments(), 'Contacts with no User have nothing to sync');
    }

    @IsTest
    static void finance_user_and_admin_are_granted() {
        if (!permSetExists()) return;
        Account a = B2BAccountAdminTestUtils.newAccount('Grant Fin Co');
        Contact financeC = newContact(a.Id, 'Fran', 'Finance', true, false);
        Contact adminC   = newContact(a.Id, 'Adam', 'Admin', false, true);
        Contact plainC   = newContact(a.Id, 'Paul', 'Plain', false, false);
        User financeU = userFor(financeC.Id, 'fas1');
        User adminU   = userFor(adminC.Id, 'fas2');
        User plainU   = userFor(plainC.Id, 'fas3');
        if (financeU == null || adminU == null || plainU == null) return;

        Test.startTest();
        FinancialAccessSyncAsync.sync(new Set<Id>{ financeC.Id, adminC.Id, plainC.Id });
        Test.stopTest();

        System.assertEquals(1, assignments(financeU.Id), 'Finance user should hold the viewer set');
        System.assertEquals(1, assignments(adminU.Id), 'Admins get the viewer set too');
        System.assertEquals(0, assignments(plainU.Id), 'A user with neither flag gets nothing');
    }

    @IsTest
    static void existing_assignment_is_not_duplicated() {
        if (!permSetExists()) return;
        Account a = B2BAccountAdminTestUtils.newAccount('Keep Fin Co');
        Contact c = newContact(a.Id, 'Kim', 'Keep', true, false);
        User u = userFor(c.Id, 'fas4');
        if (u == null) return;
        preAssign(u.Id);

        Test.startTest();
        FinancialAccessSyncAsync.sync(new Set<Id>{ c.Id });
        Test.stopTest();

        System.assertEquals(1, assignments(u.Id), 'Existing assignment must be kept, not duplicated');
    }

    @IsTest
    static void user_who_no_longer_qualifies_is_revoked() {
        if (!permSetExists()) return;
        Account a = B2BAccountAdminTestUtils.newAccount('Revoke Fin Co');
        Contact c = newContact(a.Id, 'Rob', 'Revoke', false, false);
        User u = userFor(c.Id, 'fas5');
        if (u == null) return;
        preAssign(u.Id);
        System.assertEquals(1, assignments(u.Id));

        Test.startTest();
        FinancialAccessSyncAsync.sync(new Set<Id>{ c.Id });
        Test.stopTest();

        System.assertEquals(0, assignments(u.Id), 'Viewer set should be removed when neither flag is set');
    }
}
