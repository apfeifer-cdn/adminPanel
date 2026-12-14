@IsTest
private class B2BAccountAdminControllerTest {

    /**
     * Runs a full admin flow as a community admin: list users, flip a couple
     * of Contact flags, invite an uninvited Contact, and check audit rows.
     * Skips when the org lacks a community-capable profile (required to create
     * a buyer User in the test context).
     */
    @IsTest
    static void admin_can_manage_own_account_users() {
        Profile communityProfile = B2BAccountAdminTestUtils.findCommunityProfile();
        if (communityProfile == null) {
            System.debug('Skipping: no community profile available in this org.');
            return;
        }
        if (!B2BAccountAdminTestUtils.hasStatusConfig()) return;
        B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

        Account a = B2BAccountAdminTestUtils.newAccount('Acme Co');
        Contact adminC = B2BAccountAdminTestUtils.newContact(a.Id, 'Alice', 'Admin', true);
        Contact buyerC = B2BAccountAdminTestUtils.newContact(a.Id, 'Bob', 'Buyer', false);

        User adminU;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            adminU = B2BAccountAdminTestUtils.newCommunityUser(adminC.Id, 'adm1');
            if (adminU == null) {
                return;
            }
            // Grants FLS on the panel's Contact fields (the service checks it).
            B2BAccountAdminTestUtils.assignPermSet(adminU.Id, B2BAccountAdminTestUtils.PERMSET_ACCOUNT_ADMIN);
        }
        if (adminU == null) return;

        Test.startTest();
        System.runAs(adminU) {
            System.assertEquals(true, B2BAccountAdminController.isCallerAdmin());

            List<B2BAccountAdminService.UserRow> rows = B2BAccountAdminController.listAccountUsers(
                cfg.adminField, cfg.purchaseField, cfg.allOrdersField, cfg.financialField,
                cfg.statusField, cfg.approvedValue, cfg.revokedValue);
            System.assertEquals(2, rows.size(), 'Both contacts should be listed');
            System.assertEquals(true, rows[0].isCurrentUser, 'Caller sorts first and is flagged as self');

            B2BAccountAdminController.setContactFlag(
                buyerC.Id, cfg.allOrdersField, true, B2BAccountAdminService.TOGGLE_ALL_ORDERS);
            System.assertEquals(true, B2BAccountAdminTestUtils.flag(buyerC.Id, cfg.allOrdersField));

            B2BAccountAdminController.setContactFlag(
                buyerC.Id, cfg.adminField, true, B2BAccountAdminService.TOGGLE_ADMIN);
            System.assertEquals(true, B2BAccountAdminTestUtils.flag(buyerC.Id, cfg.adminField));

            B2BAccountAdminController.inviteExistingContact(buyerC.Id,
                cfg.adminField, cfg.purchaseField, cfg.allOrdersField, cfg.financialField,
                cfg.statusField, cfg.approvedValue, cfg.revokedValue, cfg.driCompanyValue);
            System.assertEquals(true, B2BAccountAdminTestUtils.isApproved(buyerC.Id, cfg));

            Id newId = B2BAccountAdminController.createContact(
                'Cara', 'Created', 'cara.created@example.invalid',
                cfg.adminField, cfg.purchaseField, cfg.allOrdersField, cfg.financialField,
                cfg.statusField, cfg.approvedValue, cfg.revokedValue,
                false, true, false, false, cfg.driCompanyValue);
            System.assertEquals(a.Id, [SELECT AccountId FROM Contact WHERE Id = :newId].AccountId);
            System.assertEquals(true, B2BAccountAdminTestUtils.isApproved(newId, cfg));

            List<Admin_Audit__c> audits = B2BAccountAdminController.getAuditLog();
            System.assert(audits.size() >= 4, 'Expected audit rows for each change, got ' + audits.size());
        }
        Test.stopTest();
    }

    @IsTest
    static void non_admin_is_rejected() {
        Account a = B2BAccountAdminTestUtils.newAccount('Acme Co');
        Contact nonAdminC = B2BAccountAdminTestUtils.newContact(a.Id, 'Nora', 'NotAdmin', false);
        User nonAdminU = B2BAccountAdminTestUtils.newCommunityUser(nonAdminC.Id, 'nora1');
        if (nonAdminU == null) return;
        B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

        Boolean threw = false;
        System.runAs(nonAdminU) {
            System.assertEquals(false, B2BAccountAdminController.isCallerAdmin());
            try {
                B2BAccountAdminController.listAccountUsers(
                    cfg.adminField, cfg.purchaseField, cfg.allOrdersField, cfg.financialField,
                cfg.statusField, cfg.approvedValue, cfg.revokedValue);
            } catch (AuraHandledException e) {
                threw = true;
            }
        }
        System.assert(threw, 'Non-admin must be rejected');
    }

    @IsTest
    static void cross_account_target_is_rejected() {
        Account acme = B2BAccountAdminTestUtils.newAccount('Acme');
        Account other = B2BAccountAdminTestUtils.newAccount('Other Co');

        Contact adminC  = B2BAccountAdminTestUtils.newContact(acme.Id, 'Alice', 'Admin', true);
        Contact attackC = B2BAccountAdminTestUtils.newContact(other.Id, 'Victim', 'Target', false);

        User adminU = B2BAccountAdminTestUtils.newCommunityUser(adminC.Id, 'adm2');
        if (adminU == null) return;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            B2BAccountAdminTestUtils.assignPermSet(adminU.Id, B2BAccountAdminTestUtils.PERMSET_ACCOUNT_ADMIN);
        }
        B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

        Integer rejected = 0;
        System.runAs(adminU) {
            try {
                B2BAccountAdminController.setContactFlag(
                    attackC.Id, cfg.allOrdersField, true, B2BAccountAdminService.TOGGLE_ALL_ORDERS);
            } catch (AuraHandledException e) {
                rejected++;
            }
            try {
                B2BAccountAdminController.inviteExistingContact(attackC.Id,
                    cfg.adminField, cfg.purchaseField, cfg.allOrdersField, cfg.financialField,
                    cfg.statusField, cfg.approvedValue, cfg.revokedValue, cfg.driCompanyValue);
            } catch (AuraHandledException e) {
                rejected++;
            }
            try {
                B2BAccountAdminController.setContactEmail(attackC.Id, 'hijack@example.invalid');
            } catch (AuraHandledException e) {
                rejected++;
            }
        }
        System.assertEquals(3, rejected, 'Every cross-Account target must be rejected');
        System.assertEquals(false, B2BAccountAdminTestUtils.flag(attackC.Id, cfg.allOrdersField));
    }

    @IsTest
    static void bad_field_name_surfaces_as_aura_exception() {
        Account a = B2BAccountAdminTestUtils.newAccount('Acme');
        Contact adminC = B2BAccountAdminTestUtils.newContact(a.Id, 'Alice', 'Admin', true);
        Contact buyerC = B2BAccountAdminTestUtils.newContact(a.Id, 'Bob', 'Buyer', false);
        User adminU = B2BAccountAdminTestUtils.newCommunityUser(adminC.Id, 'adm3');
        if (adminU == null) return;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            B2BAccountAdminTestUtils.assignPermSet(adminU.Id, B2BAccountAdminTestUtils.PERMSET_ACCOUNT_ADMIN);
        }

        Boolean threw = false;
        System.runAs(adminU) {
            try {
                B2BAccountAdminController.setContactFlag(buyerC.Id, 'Email', true, 'admin');
            } catch (AuraHandledException e) {
                threw = true;
            }
        }
        System.assert(threw, 'Non-checkbox field must be rejected');
    }

    /** Admin + buyer, both with Users, admin holding the panel permission set. */
    private class Pair {
        Account a; Contact adminC; Contact buyerC; User adminU; User buyerU;
        B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();
    }

    private static Pair setupPair(String suffix) {
        if (B2BAccountAdminTestUtils.findCommunityProfile() == null) return null;
        if (!B2BAccountAdminTestUtils.hasStatusConfig()) return null;
        Pair p = new Pair();
        p.a      = B2BAccountAdminTestUtils.newAccount('Acme ' + suffix);
        p.adminC = B2BAccountAdminTestUtils.newContact(p.a.Id, 'Alice', 'Admin' + suffix, true);
        p.buyerC = B2BAccountAdminTestUtils.newContact(p.a.Id, 'Bob', 'Buyer' + suffix, false);
        System.runAs(new User(Id = UserInfo.getUserId())) {
            p.adminU = B2BAccountAdminTestUtils.newCommunityUser(p.adminC.Id, 'a' + suffix);
            p.buyerU = B2BAccountAdminTestUtils.newCommunityUser(p.buyerC.Id, 'b' + suffix);
            if (p.adminU != null) {
                B2BAccountAdminTestUtils.assignPermSet(p.adminU.Id, B2BAccountAdminTestUtils.PERMSET_ACCOUNT_ADMIN);
            }
        }
        return (p.adminU == null || p.buyerU == null) ? null : p;
    }

    @IsTest
    static void admin_can_deactivate_a_buyer_but_not_themselves() {
        Pair p = setupPair('d1');
        if (p == null) return;
        B2BAccountAdminTestUtils.approve(p.buyerC.Id, p.cfg);

        Test.startTest();
        System.runAs(p.adminU) {
            Boolean selfBlocked = false;
            try {
                B2BAccountAdminController.deactivateUser(p.adminU.Id,
                    p.cfg.adminField, p.cfg.purchaseField, p.cfg.allOrdersField, p.cfg.financialField,
                    p.cfg.statusField, p.cfg.approvedValue, p.cfg.revokedValue);
            } catch (AuraHandledException e) {
                selfBlocked = true;
            }
            System.assert(selfBlocked, 'An admin must not deactivate themselves');

            B2BAccountAdminController.deactivateUser(p.buyerU.Id,
                p.cfg.adminField, p.cfg.purchaseField, p.cfg.allOrdersField, p.cfg.financialField,
                p.cfg.statusField, p.cfg.approvedValue, p.cfg.revokedValue);
        }
        Test.stopTest();

        System.assertEquals(false, [SELECT IsActive FROM User WHERE Id = :p.buyerU.Id].IsActive);
        System.assertEquals(false, B2BAccountAdminTestUtils.isApproved(p.buyerC.Id, p.cfg));
        System.assertEquals(true,  [SELECT IsActive FROM User WHERE Id = :p.adminU.Id].IsActive);
    }

    @IsTest
    static void admin_can_reactivate_a_buyer() {
        Pair p = setupPair('r1');
        if (p == null) return;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            update new User(Id = p.buyerU.Id, IsActive = false);
        }

        Test.startTest();
        System.runAs(p.adminU) {
            B2BAccountAdminController.reactivateUser(p.buyerU.Id,
                p.cfg.adminField, p.cfg.purchaseField, p.cfg.allOrdersField, p.cfg.financialField,
                p.cfg.statusField, p.cfg.approvedValue, p.cfg.revokedValue);
        }
        Test.stopTest();

        System.assertEquals(true, [SELECT IsActive FROM User WHERE Id = :p.buyerU.Id].IsActive);
        System.assertEquals(true, B2BAccountAdminTestUtils.isApproved(p.buyerC.Id, p.cfg));
    }

    @IsTest
    static void admin_can_reset_a_buyer_password_but_not_their_own() {
        Pair p = setupPair('p1');
        if (p == null) return;

        System.runAs(p.adminU) {
            B2BAccountAdminController.triggerPasswordReset(p.buyerU.Id);

            Boolean selfBlocked = false;
            try {
                B2BAccountAdminController.triggerPasswordReset(p.adminU.Id);
            } catch (AuraHandledException e) {
                selfBlocked = true;
            }
            System.assert(selfBlocked, 'Self password reset must be refused');

            List<Admin_Audit__c> audits = B2BAccountAdminController.getAuditLog();
            System.assertEquals(1, audits.size());
            System.assertEquals(B2BAuditService.ACTION_RESET_PASSWORD, audits[0].Action__c);
        }
    }

    @IsTest
    static void admin_can_cancel_an_invite_and_fix_an_email() {
        Pair p = setupPair('c1');
        if (p == null) return;
        Contact pending = B2BAccountAdminTestUtils.newContact(p.a.Id, 'Pat', 'Pending', false);
        B2BAccountAdminTestUtils.approve(pending.Id, p.cfg);
        Contact blank = new Contact(AccountId = p.a.Id, LastName = 'Blank');
        B2BAccountAdminTestUtils.insertContact(blank);

        System.runAs(p.adminU) {
            B2BAccountAdminController.cancelInvite(pending.Id,
                p.cfg.adminField, p.cfg.purchaseField, p.cfg.allOrdersField, p.cfg.financialField,
                p.cfg.statusField, p.cfg.approvedValue, p.cfg.revokedValue);
            System.assertEquals(false, B2BAccountAdminTestUtils.isApproved(pending.Id, p.cfg));

            B2BAccountAdminController.setContactEmail(blank.Id, 'blank.c1@example.invalid');
            System.assertEquals('blank.c1@example.invalid', [SELECT Email FROM Contact WHERE Id = :blank.Id].Email);

            // Duplicate email surfaces as an AuraHandledException with a message.
            Boolean rejected = false;
            try {
                B2BAccountAdminController.setContactEmail(blank.Id, p.buyerC.Email);
            } catch (AuraHandledException e) {
                rejected = true;
            }
            System.assert(rejected, 'Duplicate email must be rejected');

            // Admin cannot be granted at creation through the controller either.
            Boolean adminRejected = false;
            try {
                B2BAccountAdminController.createContact('Early', 'Admin', 'early.c1@example.invalid',
                    p.cfg.adminField, p.cfg.purchaseField, p.cfg.allOrdersField, p.cfg.financialField,
                    p.cfg.statusField, p.cfg.approvedValue, p.cfg.revokedValue,
                    true, false, false, null, p.cfg.driCompanyValue);
            } catch (AuraHandledException e) {
                adminRejected = true;
            }
            System.assert(adminRejected, 'Admin at creation must be rejected');
        }
    }
}
