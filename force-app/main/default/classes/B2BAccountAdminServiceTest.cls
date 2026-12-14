@IsTest
private class B2BAccountAdminServiceTest {

    @IsTest
    static void setContactFlag_writes_field_and_audits() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Avery', 'Audit', false);

            B2BAccountAdminService.setContactFlag(
                a.Id, c.Id, 'Can_View_All_Orders__c', true, B2BAccountAdminService.TOGGLE_ALL_ORDERS);
            System.assertEquals(true, B2BAccountAdminTestUtils.flag(c.Id, 'Can_View_All_Orders__c'));

            // Field names are matched case-insensitively and trimmed.
            B2BAccountAdminService.setContactFlag(
                a.Id, c.Id, ' can_view_all_orders__c ', false, B2BAccountAdminService.TOGGLE_ALL_ORDERS);
            System.assertEquals(false, B2BAccountAdminTestUtils.flag(c.Id, 'Can_View_All_Orders__c'));

            B2BAccountAdminService.setContactFlag(
                a.Id, c.Id, 'Is_Finance_User__c', true, B2BAccountAdminService.TOGGLE_FINANCIAL);
            System.assertEquals(true, B2BAccountAdminTestUtils.flag(c.Id, 'Is_Finance_User__c'));

            List<Admin_Audit__c> audits = [
                SELECT Action__c, Details__c FROM Admin_Audit__c WHERE Account__c = :a.Id ORDER BY CreatedDate, Id
            ];
            System.assertEquals(3, audits.size());
            System.assertEquals(B2BAuditService.ACTION_GRANT_ORDER_VISIBILITY,  audits[0].Action__c);
            System.assertEquals(B2BAuditService.ACTION_REVOKE_ORDER_VISIBILITY, audits[1].Action__c);
            System.assertEquals(B2BAuditService.ACTION_GRANT_FINANCIAL,         audits[2].Action__c);
            System.assert(audits[0].Details__c.contains('Can_View_All_Orders__c set to true'), audits[0].Details__c);
        }
    }

    @IsTest
    static void legacy_wrappers_write_default_fields() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Leg', 'Acy', false);

            B2BAccountAdminService.setAllOrdersVisibility(a.Id, c.Id, true);
            B2BAccountAdminService.setAdminRole(a.Id, c.Id, true);

            Contact after = [SELECT Is_Account_Admin__c, Can_View_All_Orders__c FROM Contact WHERE Id = :c.Id];
            System.assertEquals(true, after.Can_View_All_Orders__c);
            System.assertEquals(true, after.Is_Account_Admin__c);
            System.assertEquals(2, [SELECT COUNT() FROM Admin_Audit__c WHERE Account__c = :a.Id]);
        }
    }

    @IsTest
    static void auditActionFor_maps_every_toggle() {
        System.assertEquals(B2BAuditService.ACTION_GRANT_ADMIN,
            B2BAccountAdminService.auditActionFor(B2BAccountAdminService.TOGGLE_ADMIN, true));
        System.assertEquals(B2BAuditService.ACTION_REVOKE_ADMIN,
            B2BAccountAdminService.auditActionFor(B2BAccountAdminService.TOGGLE_ADMIN, false));
        System.assertEquals(B2BAuditService.ACTION_GRANT_PURCHASE,
            B2BAccountAdminService.auditActionFor(B2BAccountAdminService.TOGGLE_PURCHASE, true));
        System.assertEquals(B2BAuditService.ACTION_REVOKE_PURCHASE,
            B2BAccountAdminService.auditActionFor(B2BAccountAdminService.TOGGLE_PURCHASE, false));
        System.assertEquals(B2BAuditService.ACTION_GRANT_ORDER_VISIBILITY,
            B2BAccountAdminService.auditActionFor(B2BAccountAdminService.TOGGLE_ALL_ORDERS, true));
        System.assertEquals(B2BAuditService.ACTION_REVOKE_FINANCIAL,
            B2BAccountAdminService.auditActionFor(B2BAccountAdminService.TOGGLE_FINANCIAL, false));
        System.assertEquals(B2BAuditService.ACTION_GRANT_FLAG,
            B2BAccountAdminService.auditActionFor('something-else', true));
        System.assertEquals(B2BAuditService.ACTION_REVOKE_FLAG,
            B2BAccountAdminService.auditActionFor(null, false));
    }

    @IsTest
    static void setContactFlag_rejects_bad_fields() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Bad', 'Field', false);

            assertRejected(a.Id, c.Id, null,                 'not configured');
            assertRejected(a.Id, c.Id, 'No_Such_Field__c',   'does not exist');
            assertRejected(a.Id, c.Id, 'Email',              'not a checkbox');
            assertRejected(a.Id, c.Id, 'Id; DELETE Contact', 'does not exist');

            System.assertEquals(0, [SELECT COUNT() FROM Admin_Audit__c WHERE Account__c = :a.Id]);
        }
    }

    private static void assertRejected(Id accountId, Id contactId, String field, String expectedFragment) {
        try {
            B2BAccountAdminService.setContactFlag(accountId, contactId, field, true, 'admin');
            System.assert(false, 'Expected rejection for field "' + field + '"');
        } catch (B2BAccountAdminService.AdminException e) {
            System.assert(e.getMessage().containsIgnoreCase(expectedFragment),
                'Unexpected message for "' + field + '": ' + e.getMessage());
        }
    }

    @IsTest
    static void createContact_writes_contact_flags_and_invite() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            B2BAccountAdminService.CreateContactPayload p = new B2BAccountAdminService.CreateContactPayload();
            p.firstName      = 'Nina';
            p.lastName       = 'New';
            p.email          = 'nina.new@example.invalid';
            p.grantAdmin     = null;
            p.grantPurchase  = true;
            p.grantAllOrders = true;
            p.grantFinancial = null;

            Id contactId = B2BAccountAdminService.createContact(a.Id, p, cfg);

            Contact c = [SELECT AccountId, FirstName, LastName, Email FROM Contact WHERE Id = :contactId];
            System.assertEquals(a.Id, c.AccountId);
            System.assertEquals('Nina', c.FirstName);
            System.assertEquals('nina.new@example.invalid', c.Email, 'Email must land on the Contact');
            System.assertEquals(false, B2BAccountAdminTestUtils.flag(contactId, cfg.adminField));
            System.assertEquals(true, B2BAccountAdminTestUtils.flag(contactId, cfg.allOrdersField));
            System.assertEquals(true, B2BAccountAdminTestUtils.isApproved(contactId, cfg),
                'Status must be approved so the ContactTrigger provisions the user');
            if (cfg.driCompanyValue != null) {
                System.assertEquals(cfg.driCompanyValue, driCompanies(contactId),
                    'A new Contact gets exactly this site\'s DRI company');
            }

            List<Admin_Audit__c> audits = [SELECT Action__c FROM Admin_Audit__c WHERE Account__c = :a.Id];
            System.assertEquals(1, audits.size());
            System.assertEquals(B2BAuditService.ACTION_CREATE_CONTACT, audits[0].Action__c);

            // Same email again on the same Account: already invited, no duplicate.
            try {
                B2BAccountAdminService.createContact(a.Id, p, cfg);
                System.assert(false, 'Expected already-invited rejection');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('already been invited'), e.getMessage());
            }
            System.assertEquals(1, [SELECT COUNT() FROM Contact WHERE AccountId = :a.Id]);
        }
    }

    @IsTest
    static void createContact_leaves_a_hidden_flag_untouched() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact existing = B2BAccountAdminTestUtils.newContact(a.Id, 'Fin', 'Flag', false);
            existing.Is_Finance_User__c = true;
            update existing;

            B2BAccountAdminService.CreateContactPayload p = new B2BAccountAdminService.CreateContactPayload();
            p.firstName      = 'Fin';
            p.lastName       = 'Flag';
            p.email          = existing.Email;
            p.grantAdmin     = false;
            p.grantPurchase  = false;
            p.grantAllOrders = false;
            p.grantFinancial = null;   // column hidden in Builder

            B2BAccountAdminService.createContact(a.Id, p, cfg);
            System.assertEquals(true, [SELECT Is_Finance_User__c FROM Contact WHERE Id = :existing.Id].Is_Finance_User__c,
                'A null grant must not overwrite the field');
        }
    }

    @IsTest
    static void createContact_reuses_existing_contact_by_email() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact existing = B2BAccountAdminTestUtils.newContact(a.Id, 'Eve', 'Existing', false);

            B2BAccountAdminService.CreateContactPayload p = new B2BAccountAdminService.CreateContactPayload();
            p.firstName = 'Evelyn';
            p.lastName  = 'Existing';
            p.email     = existing.Email;

            Id contactId = B2BAccountAdminService.createContact(a.Id, p, cfg);
            System.assertEquals(existing.Id, contactId, 'Should reuse the Contact with the same email');
            System.assertEquals(1, [SELECT COUNT() FROM Contact WHERE AccountId = :a.Id]);
            System.assertEquals('Evelyn', [SELECT FirstName FROM Contact WHERE Id = :contactId].FirstName);
            System.assertEquals(true, B2BAccountAdminTestUtils.isApproved(contactId, cfg));
        }
    }

    @IsTest
    static void createContact_refuses_when_any_duplicate_has_a_user() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            if (B2BAccountAdminTestUtils.findCommunityProfile() == null) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact withUser = B2BAccountAdminTestUtils.newContact(a.Id, 'Dee', 'Dupe', false);
            // Same email on the same Account is the case under test. A different
            // name keeps name-and-email matching rules from treating it as a
            // duplicate; an org whose rule blocks it anyway can't have this case.
            Contact spare = new Contact(AccountId = a.Id, FirstName = 'Sam', LastName = 'Spare', Email = withUser.Email);
            if (!B2BAccountAdminTestUtils.tryInsertAllowingDuplicates(spare)) return;
            User u = B2BAccountAdminTestUtils.newCommunityUser(withUser.Id, 'dee1');
            if (u == null) return;

            B2BAccountAdminService.CreateContactPayload p = new B2BAccountAdminService.CreateContactPayload();
            p.firstName = 'Dee';
            p.lastName  = 'Dupe';
            p.email     = withUser.Email;

            try {
                B2BAccountAdminService.createContact(a.Id, p, cfg);
                System.assert(false, 'The email is already a login; a second invite with it can never succeed');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('already has an active user'), e.getMessage());
            }
            System.assertEquals(false, B2BAccountAdminTestUtils.isApproved(spare.Id, cfg), 'Spare must not be approved');
            System.assertEquals(2, [SELECT COUNT() FROM Contact WHERE AccountId = :a.Id], 'No third Contact');
        }
    }

    @IsTest
    static void createContact_rejects_admin_and_financial_at_creation() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            B2BAccountAdminService.CreateContactPayload p = new B2BAccountAdminService.CreateContactPayload();
            p.firstName  = 'Early';
            p.lastName   = 'Admin';
            p.email      = 'early.admin@example.invalid';
            p.grantAdmin = true;
            try {
                B2BAccountAdminService.createContact(a.Id, p, cfg);
                System.assert(false, 'Admin at creation must be rejected');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('Create the user first'), e.getMessage());
            }

            p.grantAdmin     = false;
            p.grantFinancial = true;
            try {
                B2BAccountAdminService.createContact(a.Id, p, cfg);
                System.assert(false, 'Financial access at creation must be rejected');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('Create the user first'), e.getMessage());
            }
            System.assertEquals(0, [SELECT COUNT() FROM Contact WHERE AccountId = :a.Id], 'Nothing may be created');
        }
    }

    @IsTest
    static void createContact_requires_name_and_email() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            B2BAccountAdminService.CreateContactPayload p = new B2BAccountAdminService.CreateContactPayload();
            p.firstName = 'Only';
            try {
                B2BAccountAdminService.createContact(a.Id, p, B2BAccountAdminTestUtils.config());
                System.assert(false, 'Expected validation failure');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('required'), e.getMessage());
            }
        }
    }

    @IsTest
    static void invite_and_cancel_invite_toggle_the_status() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact noEmail = new Contact(AccountId = a.Id, LastName = 'NoEmail');
            B2BAccountAdminTestUtils.insertContact(noEmail);
            try {
                B2BAccountAdminService.inviteExistingContact(a.Id, noEmail.Id, cfg);
                System.assert(false, 'Expected rejection for a Contact without email');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('no email'), e.getMessage());
            }

            Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Ivy', 'Invitee', false);
            B2BAccountAdminService.inviteExistingContact(a.Id, c.Id, cfg);
            System.assertEquals(true, B2BAccountAdminTestUtils.isApproved(c.Id, cfg));

            try {
                B2BAccountAdminService.inviteExistingContact(a.Id, c.Id, cfg);
                System.assert(false, 'Expected already-invited rejection');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('already been invited'), e.getMessage());
            }

            B2BAccountAdminService.cancelInvite(a.Id, c.Id, cfg);
            System.assertEquals(false, B2BAccountAdminTestUtils.isApproved(c.Id, cfg));
            Id cId = c.Id;
            List<Contact> cleared = Database.query(
                'SELECT ' + cfg.statusField + ' FROM Contact WHERE Id = :cId LIMIT 1');
            System.assertEquals(null, cleared[0].get(cfg.statusField),
                'Blank revoked value clears the status field');

            List<Admin_Audit__c> audits = [
                SELECT Action__c FROM Admin_Audit__c WHERE Account__c = :a.Id ORDER BY CreatedDate, Id
            ];
            System.assertEquals(2, audits.size());
            System.assertEquals(B2BAuditService.ACTION_INVITE_USER,   audits[0].Action__c);
            System.assertEquals(B2BAuditService.ACTION_CANCEL_INVITE, audits[1].Action__c);
        }
    }

    @IsTest
    static void status_field_must_be_a_picklist_with_a_value() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            // inviteExistingContact validates read access to every panel field
            // (validateForRead) before it checks the status field's type, so the
            // running user needs FLS on the flag fields too, not just a status
            // picklist. Skip like the rest of the suite when it lacks them.
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Stat', 'Us', false);

            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();
            cfg.statusField = 'Is_Finance_User__c';   // a checkbox, not a picklist
            try {
                B2BAccountAdminService.inviteExistingContact(a.Id, c.Id, cfg);
                System.assert(false, 'Expected rejection for a non-picklist status field');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('not a picklist'), e.getMessage());
            }

            cfg = B2BAccountAdminTestUtils.config();
            cfg.approvedValue = ' ';
            try {
                B2BAccountAdminService.inviteExistingContact(a.Id, c.Id, cfg);
                System.assert(false, 'Expected rejection for a blank approved value');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('not configured'), e.getMessage());
            }
        }
    }

    @IsTest
    static void email_in_use_on_account_is_rejected() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact taken = B2BAccountAdminTestUtils.newContact(a.Id, 'Terry', 'Taken', false);
            Contact blank = new Contact(AccountId = a.Id, LastName = 'Blank');
            B2BAccountAdminTestUtils.insertContact(blank);

            try {
                B2BAccountAdminService.setContactEmail(a.Id, blank.Id, taken.Email);
                System.assert(false, 'Expected duplicate-email rejection');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('already used by'), e.getMessage());
            }
            System.assertEquals(null, [SELECT Email FROM Contact WHERE Id = :blank.Id].Email);

            // Case-insensitive: SOQL compares Email without regard to case.
            try {
                B2BAccountAdminService.setContactEmail(a.Id, blank.Id, taken.Email.toUpperCase());
                System.assert(false, 'Expected duplicate-email rejection (case)');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('already used by'), e.getMessage());
            }

            // Re-saving a Contact's own email is fine.
            B2BAccountAdminService.setContactEmail(a.Id, taken.Id, taken.Email);

            // Same email on a different Account is fine (as long as no login uses it).
            Account other = B2BAccountAdminTestUtils.newAccount('Other');
            Contact elsewhere = new Contact(AccountId = other.Id, LastName = 'Elsewhere');
            B2BAccountAdminTestUtils.insertContact(elsewhere);
            B2BAccountAdminService.setContactEmail(other.Id, elsewhere.Id, taken.Email);
            System.assertEquals(taken.Email, [SELECT Email FROM Contact WHERE Id = :elsewhere.Id].Email);
        }
    }

    @IsTest
    static void email_that_is_a_login_is_rejected() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (B2BAccountAdminTestUtils.findCommunityProfile() == null) return;

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact withUser = B2BAccountAdminTestUtils.newContact(a.Id, 'Uma', 'User', false);
            User u = B2BAccountAdminTestUtils.newCommunityUser(withUser.Id, 'uma1');
            if (u == null) return;
            String login = [SELECT Username FROM User WHERE Id = :u.Id].Username;

            Contact blank = new Contact(AccountId = a.Id, LastName = 'Blank');
            B2BAccountAdminTestUtils.insertContact(blank);
            try {
                B2BAccountAdminService.setContactEmail(a.Id, blank.Id, login);
                System.assert(false, 'Expected login-in-use rejection');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('already a storefront login'), e.getMessage());
            }

            // The user's own Contact may keep its login as its email.
            B2BAccountAdminService.setContactEmail(a.Id, withUser.Id, login);
        }
    }

    @IsTest
    static void setContactEmail_updates_contact_record() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact c = new Contact(AccountId = a.Id, LastName = 'Blank');
            B2BAccountAdminTestUtils.insertContact(c);

            B2BAccountAdminService.setContactEmail(a.Id, c.Id, 'blank@example.invalid');
            System.assertEquals('blank@example.invalid', [SELECT Email FROM Contact WHERE Id = :c.Id].Email);

            try {
                B2BAccountAdminService.setContactEmail(a.Id, c.Id, ' ');
                System.assert(false, 'Expected rejection for blank email');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('required'), e.getMessage());
            }
            System.assertEquals(B2BAuditService.ACTION_UPDATE_EMAIL,
                [SELECT Action__c FROM Admin_Audit__c WHERE Account__c = :a.Id LIMIT 1].Action__c);
        }
    }

    @IsTest
    static void deactivate_clears_invite_and_deactivates_user() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            if (B2BAccountAdminTestUtils.findCommunityProfile() == null) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Carl', 'Buyer', false);
            c.put(cfg.statusField, cfg.approvedValue);
            c.Can_View_All_Orders__c = true;
            update c;

            User u = B2BAccountAdminTestUtils.newCommunityUser(c.Id, 'carl1');
            if (u == null) return;

            Test.startTest();
            B2BAccountAdminService.deactivateUser(a.Id, u.Id, cfg);
            Test.stopTest();

            System.assertEquals(false, [SELECT IsActive FROM User WHERE Id = :u.Id].IsActive);
            System.assertEquals(false, B2BAccountAdminTestUtils.isApproved(c.Id, cfg));
            // No cascade: other flags are left alone for automation to handle.
            System.assertEquals(true, B2BAccountAdminTestUtils.flag(c.Id, 'Can_View_All_Orders__c'));
        }
    }

    @IsTest
    static void reactivate_sets_invite_and_activates_user() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            if (B2BAccountAdminTestUtils.findCommunityProfile() == null) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Rae', 'Returning', false);
            User u = B2BAccountAdminTestUtils.newCommunityUser(c.Id, 'rae1');
            if (u == null) return;
            System.runAs(new User(Id = UserInfo.getUserId())) {
                update new User(Id = u.Id, IsActive = false);
            }

            Test.startTest();
            B2BAccountAdminService.reactivateUser(a.Id, u.Id, cfg);
            Test.stopTest();

            System.assertEquals(true, [SELECT IsActive FROM User WHERE Id = :u.Id].IsActive);
            System.assertEquals(true, B2BAccountAdminTestUtils.isApproved(c.Id, cfg));
        }
    }

    @IsTest
    static void listAccountUsers_reports_flags_and_status() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact admin   = B2BAccountAdminTestUtils.newContact(a.Id, 'Alice', 'Admin', true);
            Contact pending = B2BAccountAdminTestUtils.newContact(a.Id, 'Pat', 'Pending', false);
            Contact fresh   = B2BAccountAdminTestUtils.newContact(a.Id, 'Fred', 'Fresh', false);
            B2BAccountAdminTestUtils.approve(pending.Id, cfg);
            // Someone else's Contact must not appear.
            Account other = B2BAccountAdminTestUtils.newAccount('Other');
            B2BAccountAdminTestUtils.newContact(other.Id, 'Olly', 'Other', false);

            User adminUser = B2BAccountAdminTestUtils.newCommunityUser(admin.Id, 'adm1');

            List<B2BAccountAdminService.UserRow> rows = B2BAccountAdminService.listAccountUsers(a.Id, cfg);
            System.assertEquals(3, rows.size());

            Map<Id, B2BAccountAdminService.UserRow> byContact = new Map<Id, B2BAccountAdminService.UserRow>();
            for (B2BAccountAdminService.UserRow r : rows) byContact.put(r.contactId, r);

            B2BAccountAdminService.UserRow adminRow = byContact.get(admin.Id);
            System.assertEquals(true, adminRow.isAccountAdmin);
            System.assertEquals(adminUser != null, adminRow.hasUser);
            System.assertEquals(adminUser != null, adminRow.isActive);
            if (adminUser != null) {
                System.assertEquals(adminUser.Id, adminRow.userId);
                System.assertEquals(admin.Id, rows[0].contactId, 'Active users sort first');
            }

            B2BAccountAdminService.UserRow pendingRow = byContact.get(pending.Id);
            System.assertEquals(true, pendingRow.isInvited);
            System.assertEquals(cfg.approvedValue, pendingRow.commerceStatus);
            System.assertEquals(false, pendingRow.hasUser);

            B2BAccountAdminService.UserRow freshRow = byContact.get(fresh.Id);
            System.assertEquals(false, freshRow.isInvited);
            System.assertEquals(false, freshRow.isAccountAdmin);
            // Can purchase reflects whatever the org's checkbox defaults to
            // (Places Orders defaults to true in some orgs), so compare to the record.
            System.assertEquals(B2BAccountAdminTestUtils.flag(fresh.Id, cfg.purchaseField), freshRow.canPurchase);
            System.assertEquals(false, freshRow.canViewAllOrders);
            System.assertEquals(false, freshRow.hasFinancialAccess);

            // Everyone after the active users is ordered newest-modified first.
            Integer firstNonActive = adminUser != null ? 1 : 0;
            for (Integer i = firstNonActive + 1; i < rows.size(); i++) {
                System.assert(rows[i - 1].lastModified >= rows[i].lastModified,
                    'Non-active rows must be sorted by LastModifiedDate descending');
            }
        }
    }

    @IsTest
    static void lastModifiedDesc_orders_newest_first_and_nulls_last() {
        B2BAccountAdminService.UserRow older = new B2BAccountAdminService.UserRow();
        older.lastModified = Datetime.newInstance(2024, 1, 1);
        B2BAccountAdminService.UserRow newer = new B2BAccountAdminService.UserRow();
        newer.lastModified = Datetime.newInstance(2025, 1, 1);
        B2BAccountAdminService.UserRow unknown = new B2BAccountAdminService.UserRow();

        List<B2BAccountAdminService.UserRow> rows = new List<B2BAccountAdminService.UserRow>{ unknown, older, newer };
        rows.sort(new B2BAccountAdminService.LastModifiedDesc());

        System.assertEquals(newer, rows[0]);
        System.assertEquals(older, rows[1]);
        System.assertEquals(unknown, rows[2]);
    }

    // ---------- DRI company (Associated_DRI_Companies__c) ----------

    private static String driCompanies(Id contactId) {
        Contact c = Database.query(
            'SELECT ' + B2BAccountAdminService.DRI_COMPANY_FIELD + ' FROM Contact WHERE Id = :contactId LIMIT 1'
        );
        return (String) c.get(B2BAccountAdminService.DRI_COMPANY_FIELD);
    }

    /** Both active values of the field, or null when the org lacks the field or has fewer than two values. */
    private static List<String> twoDriCompanies() {
        List<String> values = B2BAccountAdminTestUtils.activePicklistValues(B2BAccountAdminService.DRI_COMPANY_FIELD);
        return values.size() < 2 ? null : new List<String>{ values[0], values[1] };
    }

    @IsTest
    static void withValue_adds_a_company_once() {
        System.assertEquals('CDN',     B2BAccountAdminService.withValue(null, 'CDN', true));
        System.assertEquals('CDN',     B2BAccountAdminService.withValue(' ', 'CDN', true));
        System.assertEquals('CDN;DDT', B2BAccountAdminService.withValue('CDN', 'DDT', true));
        System.assertEquals('CDN;DDT', B2BAccountAdminService.withValue('CDN;DDT', 'ddt', true), 'Already present');
        System.assert(B2BAccountAdminService.withValue('DDT', 'CDN', true).equals('DDT;CDN'), 'Existing value kept first');
        System.assert(B2BAccountAdminService.withValue('DDT', 'CDN', false).equals('CDN'), 'Single-select replaces');
        System.assert(B2BAccountAdminService.withValue('CDN', 'cdn', false).equals('CDN'), 'Single-select unchanged');
    }

    @IsTest
    static void createContact_requires_the_dri_company_when_the_org_has_the_field() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();
            if (cfg.driCompanyValue == null) return;   // org without the field

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            B2BAccountAdminService.CreateContactPayload p = new B2BAccountAdminService.CreateContactPayload();
            p.firstName = 'Dri';
            p.lastName  = 'Missing';
            p.email     = 'dri.missing@example.invalid';

            cfg.driCompanyValue = ' ';
            try {
                B2BAccountAdminService.createContact(a.Id, p, cfg);
                System.assert(false, 'Expected rejection when the DRI company is not configured');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('DRI company for this site is not configured'), e.getMessage());
            }

            cfg.driCompanyValue = 'NOT_A_COMPANY';
            try {
                B2BAccountAdminService.createContact(a.Id, p, cfg);
                System.assert(false, 'Expected rejection for an unknown DRI company');
            } catch (B2BAccountAdminService.AdminException e) {
                System.assert(e.getMessage().contains('is not an active value'), e.getMessage());
            }
            System.assertEquals(0, [SELECT COUNT() FROM Contact WHERE AccountId = :a.Id], 'Nothing may be created');
        }
    }

    @IsTest
    static void reused_and_invited_contacts_keep_their_other_dri_company() {
        System.runAs(B2BAccountAdminTestUtils.panelUser()) {
            if (!B2BAccountAdminTestUtils.canEditPanelFields()) return;
            List<String> companies = twoDriCompanies();
            if (companies == null) return;
            B2BAccountAdminService.FieldConfig cfg = B2BAccountAdminTestUtils.config();
            cfg.driCompanyValue = companies[1].toLowerCase();   // matched case-insensitively

            Account a = B2BAccountAdminTestUtils.newAccount('Acme');
            Contact reused = new Contact(AccountId = a.Id, FirstName = 'Rey', LastName = 'Used',
                Email = 'rey.used@example.invalid');
            reused.put(B2BAccountAdminService.DRI_COMPANY_FIELD, companies[0]);
            B2BAccountAdminTestUtils.insertContact(reused);
            Contact invited = new Contact(AccountId = a.Id, FirstName = 'Ivo', LastName = 'Vited',
                Email = 'ivo.vited@example.invalid');
            invited.put(B2BAccountAdminService.DRI_COMPANY_FIELD, companies[0]);
            B2BAccountAdminTestUtils.insertContact(invited);

            B2BAccountAdminService.CreateContactPayload p = new B2BAccountAdminService.CreateContactPayload();
            p.firstName = 'Rey';
            p.lastName  = 'Used';
            p.email     = reused.Email;
            System.assertEquals(reused.Id, B2BAccountAdminService.createContact(a.Id, p, cfg));
            B2BAccountAdminService.inviteExistingContact(a.Id, invited.Id, cfg);

            String both = companies[0] + ';' + companies[1];
            System.assertEquals(both, driCompanies(reused.Id), 'Add user keeps the other company');
            System.assertEquals(both, driCompanies(invited.Id), 'Invite keeps the other company');
            System.assertEquals(true, B2BAccountAdminTestUtils.isApproved(invited.Id, cfg));

            // Invite without a configured company leaves the field alone.
            Contact plain = B2BAccountAdminTestUtils.newContact(a.Id, 'Pia', 'Plain', false);
            String before = driCompanies(plain.Id);
            cfg.driCompanyValue = null;
            B2BAccountAdminService.inviteExistingContact(a.Id, plain.Id, cfg);
            System.assertEquals(before, driCompanies(plain.Id));

            Admin_Audit__c audit = [
                SELECT Details__c FROM Admin_Audit__c
                WHERE Target_Contact__c = :invited.Id LIMIT 1
            ];
            System.assert(audit.Details__c.contains(B2BAccountAdminService.DRI_COMPANY_FIELD + ' includes ' + companies[1]),
                audit.Details__c);
        }
    }
}
