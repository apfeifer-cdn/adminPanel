/**
 * Tests for FinancialAccessController: listing an admin's account members and
 * granting / revoking Is_Finance_User__c, with the authorization rule that
 * the caller must be an Account Admin acting on their own account.
 *
 * The authorization rule and the member read/write helpers are tested
 * directly so they're covered in any org. The end-to-end tests run as a
 * community admin and skip (return early) when the org can't create one or
 * lacks the B2B_Account_Admin permission set that grants FLS on the flags.
 */
@IsTest
private class FinancialAccessControllerTest {

    private static Boolean adminPermSetExists() {
        return ![
            SELECT Id FROM PermissionSet
            WHERE Name = :B2BAccountAdminTestUtils.PERMSET_ACCOUNT_ADMIN LIMIT 1
        ].isEmpty();
    }

    private static Boolean financeFlag(Id contactId) {
        return B2BAccountAdminTestUtils.flag(contactId, 'Is_Finance_User__c');
    }

    /** Community User for the Contact holding B2B_Account_Admin, or null when the org can't provide one. */
    private static User communityUser(Id contactId, String suffix) {
        if (!adminPermSetExists()) return null;
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            u = B2BAccountAdminTestUtils.newCommunityUser(contactId, suffix);
            if (u != null && [
                SELECT COUNT() FROM PermissionSetAssignment
                WHERE AssigneeId = :u.Id
                AND PermissionSet.Name = :B2BAccountAdminTestUtils.PERMSET_ACCOUNT_ADMIN
            ] == 0) {
                B2BAccountAdminTestUtils.assignPermSet(u.Id, B2BAccountAdminTestUtils.PERMSET_ACCOUNT_ADMIN);
            }
        }
        return u;
    }

    // ---- Authorization rule -------------------------------------------------

    @IsTest
    static void authorize_requires_admin_on_same_account() {
        Account a = B2BAccountAdminTestUtils.newAccount('Auth Co');
        Account other = B2BAccountAdminTestUtils.newAccount('Other Auth Co');

        System.assertEquals(true,  FinancialAccessController.authorize(true,  a.Id, a.Id), 'Admin on own account');
        System.assertEquals(false, FinancialAccessController.authorize(false, a.Id, a.Id), 'Not an admin');
        System.assertEquals(false, FinancialAccessController.authorize(null,  a.Id, a.Id), 'Admin flag unknown');
        System.assertEquals(false, FinancialAccessController.authorize(true,  a.Id, other.Id), 'Different account');
        System.assertEquals(false, FinancialAccessController.authorize(true,  null, null), 'Admin with no account');
        System.assertEquals(false, FinancialAccessController.authorize(true,  a.Id, null), 'Unknown target');
    }

    // ---- Member read / write helpers ----------------------------------------

    @IsTest
    static void members_for_account_lists_only_that_account_sorted_by_name() {
        Account a = B2BAccountAdminTestUtils.newAccount('Members Co');
        Account other = B2BAccountAdminTestUtils.newAccount('Not Members Co');
        Contact zed = B2BAccountAdminTestUtils.newContact(a.Id, 'Zed', 'Zulu', false);
        Contact amy = B2BAccountAdminTestUtils.newContact(a.Id, 'Amy', 'Alpha', true);
        B2BAccountAdminTestUtils.newContact(other.Id, 'Olly', 'Outsider', false);

        Test.startTest();
        List<FinancialAccessController.MemberView> members =
            FinancialAccessController.membersForAccount(a.Id);
        Test.stopTest();

        System.assertEquals(2, members.size(), 'Only contacts on the account are listed');
        System.assertEquals(amy.Id, members[0].contactId, 'Sorted by name');
        System.assertEquals(zed.Id, members[1].contactId);
        System.assertEquals('Amy Alpha', members[0].name);
        System.assertEquals(true,  members[0].isAdmin);
        System.assertEquals(false, members[1].isAdmin);
        System.assertEquals(false, members[0].canViewFinancials);
    }

    @IsTest
    static void apply_access_sets_and_clears_flag() {
        Account a = B2BAccountAdminTestUtils.newAccount('Apply Co');
        Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Fay', 'Flag', false);

        Test.startTest();
        FinancialAccessController.applyAccess(c.Id, true);
        System.assertEquals(true, financeFlag(c.Id), 'Flag should be granted');
        FinancialAccessController.applyAccess(c.Id, false);
        Test.stopTest();

        System.assertEquals(false, financeFlag(c.Id), 'Flag should be revoked');
    }

    // ---- Public entry points: callers who aren't account admins ------------

    @IsTest
    static void internal_user_without_contact_gets_no_members_and_cannot_set_access() {
        Account a = B2BAccountAdminTestUtils.newAccount('Internal Co');
        Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Ian', 'Internal', false);

        Boolean threw = false;
        Test.startTest();
        // The running test user is internal (no Contact), so not an Account Admin.
        System.assertEquals(0, FinancialAccessController.getAccountMembers().size());
        try {
            FinancialAccessController.setFinancialAccess(c.Id, true);
        } catch (AuraHandledException e) {
            threw = true;
        }
        Test.stopTest();

        System.assert(threw, 'A caller with no admin Contact must be rejected');
        System.assertEquals(false, financeFlag(c.Id), 'Flag must not change');
    }

    @IsTest
    static void non_admin_community_user_gets_no_members_and_cannot_set_access() {
        Account a = B2BAccountAdminTestUtils.newAccount('Non Admin Co');
        Contact selfC = B2BAccountAdminTestUtils.newContact(a.Id, 'Nina', 'NonAdmin', false);
        Contact peerC = B2BAccountAdminTestUtils.newContact(a.Id, 'Pete', 'Peer', false);
        User u = communityUser(selfC.Id, 'fac1');
        if (u == null) return;

        Boolean threw = false;
        Test.startTest();
        System.runAs(u) {
            System.assertEquals(0, FinancialAccessController.getAccountMembers().size());
            try {
                FinancialAccessController.setFinancialAccess(peerC.Id, true);
            } catch (AuraHandledException e) {
                threw = true;
            }
        }
        Test.stopTest();

        System.assert(threw, 'A non-admin must be rejected');
        System.assertEquals(false, financeFlag(peerC.Id), 'Flag must not change');
    }

    // ---- Public entry points: account admin --------------------------------

    @IsTest
    static void admin_lists_members_and_toggles_financial_access() {
        Account a = B2BAccountAdminTestUtils.newAccount('Admin Fin Co');
        Contact adminC = B2BAccountAdminTestUtils.newContact(a.Id, 'Alice', 'Admin', true);
        Contact buyerC = B2BAccountAdminTestUtils.newContact(a.Id, 'Bob', 'Buyer', false);
        User adminU = communityUser(adminC.Id, 'fac2');
        if (adminU == null) return;

        List<FinancialAccessController.MemberView> members;
        Test.startTest();
        System.runAs(adminU) {
            members = FinancialAccessController.getAccountMembers();
            FinancialAccessController.setFinancialAccess(buyerC.Id, true);
        }
        System.assertEquals(true, financeFlag(buyerC.Id), 'Admin should grant financial access');
        System.runAs(adminU) {
            FinancialAccessController.setFinancialAccess(buyerC.Id, null);
        }
        Test.stopTest();

        System.assertEquals(2, members.size(), 'Both contacts on the account are listed');
        System.assertEquals(false, financeFlag(buyerC.Id), 'A null grant is treated as revoke');
    }

    @IsTest
    static void admin_cannot_set_access_on_another_account() {
        Account acme = B2BAccountAdminTestUtils.newAccount('Acme Fin');
        Account other = B2BAccountAdminTestUtils.newAccount('Other Fin');
        Contact adminC  = B2BAccountAdminTestUtils.newContact(acme.Id, 'Alma', 'Admin', true);
        Contact targetC = B2BAccountAdminTestUtils.newContact(other.Id, 'Tess', 'Target', false);
        User adminU = communityUser(adminC.Id, 'fac3');
        if (adminU == null) return;

        Boolean threw = false;
        Test.startTest();
        System.runAs(adminU) {
            try {
                FinancialAccessController.setFinancialAccess(targetC.Id, true);
            } catch (AuraHandledException e) {
                threw = true;
            }
        }
        Test.stopTest();

        System.assert(threw, 'Cross-account change must be rejected');
        System.assertEquals(false, financeFlag(targetC.Id), 'Flag must not change');
    }
}
