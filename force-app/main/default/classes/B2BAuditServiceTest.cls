@IsTest
private class B2BAuditServiceTest {

    @IsTest
    static void inline_write_in_test_context() {
        Account a = B2BAccountAdminTestUtils.newAccount('Acme');
        Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Log', 'Row', false);

        B2BAuditService.log(a.Id, c.Id, null, B2BAuditService.ACTION_GRANT_ADMIN, 'inline');

        List<Admin_Audit__c> rows = [
            SELECT Account__c, Target_Contact__c, Actor__c, Action__c, Details__c
            FROM Admin_Audit__c WHERE Account__c = :a.Id
        ];
        System.assertEquals(1, rows.size());
        System.assertEquals(c.Id, rows[0].Target_Contact__c);
        System.assertEquals(UserInfo.getUserId(), rows[0].Actor__c);
        System.assertEquals(B2BAuditService.ACTION_GRANT_ADMIN, rows[0].Action__c);
        System.assertEquals('inline', rows[0].Details__c);
    }

    @IsTest
    static void async_write_lands_after_the_transaction() {
        Account a = B2BAccountAdminTestUtils.newAccount('Acme');
        Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Async', 'Row', false);
        B2BAuditService.forceAsyncInTests = true;

        Test.startTest();
        B2BAuditService.log(a.Id, c.Id, null, B2BAuditService.ACTION_INVITE_USER, 'async');
        System.assertEquals(0, [SELECT COUNT() FROM Admin_Audit__c WHERE Account__c = :a.Id],
            'Nothing is written until the future runs');
        Test.stopTest();

        List<Admin_Audit__c> rows = [SELECT Action__c, Details__c FROM Admin_Audit__c WHERE Account__c = :a.Id];
        System.assertEquals(1, rows.size());
        System.assertEquals(B2BAuditService.ACTION_INVITE_USER, rows[0].Action__c);
        System.assertEquals('async', rows[0].Details__c);
    }

    @IsTest
    static void async_write_failure_is_swallowed() {
        Account a = B2BAccountAdminTestUtils.newAccount('Acme');
        Contact c = B2BAccountAdminTestUtils.newContact(a.Id, 'Bad', 'Row', false);
        B2BAuditService.forceAsyncInTests = true;

        // A Contact Id in the Account lookup fails the insert inside the
        // future; the panel action that queued it must not be affected.
        Test.startTest();
        B2BAuditService.log(c.Id, c.Id, null, B2BAuditService.ACTION_CANCEL_INVITE, 'will fail');
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Admin_Audit__c WHERE Target_Contact__c = :c.Id]);
    }
}
