/**
 * Shared fixtures for B2B Account Admin tests.
 *
 * Tests need a User linked to a Contact (a "community buyer"). We look up any
 * portal-style Profile the org has (the actual name varies by sandbox), and
 * gracefully skip setup when no such Profile exists.
 *
 * The panel's Contact field names are configured in Experience Builder, so
 * tests resolve each slot to a field that is guaranteed to exist (in this repo
 * or as a standard field) when the org doesn't have the per-site defaults
 * (Places_Orders_Caps_Direct__c / Caps_Direct_Commerce_Status__c).
 */
@IsTest
public class B2BAccountAdminTestUtils {

    public static final String PERMSET_ACCOUNT_ADMIN = 'B2B_Account_Admin';

    /** Field config for tests: defaults where the org has them, repo/standard fields otherwise. */
    public static B2BAccountAdminService.FieldConfig config() {
        B2BAccountAdminService.FieldConfig cfg = new B2BAccountAdminService.FieldConfig();
        cfg.adminField     = 'Is_Account_Admin__c';
        cfg.purchaseField  = fieldOrFallback('Places_Orders_Caps_Direct__c', 'Can_View_All_Orders__c');
        cfg.allOrdersField = 'Can_View_All_Orders__c';
        cfg.financialField = 'Is_Finance_User__c';

        // Commerce status: tests deliberately use a standard Contact picklist
        // that no org automation watches, never the real per-site approval
        // field. Writing Approved to Caps_Direct_Commerce_Status__c fires the
        // org's approval flow and user-creation handler, which fault under
        // bare test data. The panel's own logic (a picklist written in its
        // own DML, read back as invited / not invited) is exercised just the
        // same. The candidate must be readable and editable by the running
        // user: Lead Source, for example, is hidden by FLS in some orgs.
        String statusField = pickStatusField();
        List<String> values = statusField == null ? new List<String>() : activePicklistValues(statusField);
        cfg.statusField   = statusField;
        cfg.approvedValue = values.isEmpty() ? null : values[0];
        cfg.revokedValue  = null;
        return cfg;
    }

    /** First standard picklist the running user can read and write, with at least one active value. */
    public static String pickStatusField() {
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.Contact.fields.getMap();
        for (String candidate : new List<String>{ 'Salutation', 'LeadSource' }) {
            Schema.SObjectField f = fields.get(candidate.toLowerCase());
            if (f == null) continue;
            Schema.DescribeFieldResult d = f.getDescribe();
            if (d.getType() == Schema.DisplayType.PICKLIST && d.isAccessible() && d.isUpdateable()
                && !activePicklistValues(candidate).isEmpty()) {
                return d.getName();
            }
        }
        return null;
    }

    public static List<String> activePicklistValues(String field) {
        List<String> out = new List<String>();
        Schema.SObjectField f = Schema.SObjectType.Contact.fields.getMap().get(field.toLowerCase());
        if (f == null) return out;
        for (Schema.PicklistEntry e : f.getDescribe().getPicklistValues()) {
            if (e.isActive()) out.add(e.getValue());
        }
        return out;
    }

    /** True when the test config resolved to a usable status picklist and value. */
    public static Boolean hasStatusConfig() {
        B2BAccountAdminService.FieldConfig cfg = config();
        return cfg.statusField != null && cfg.approvedValue != null;
    }

    /** Insert that bypasses blocking duplicate rules, for fixtures that need a duplicate on purpose. */
    public static void insertAllowingDuplicates(SObject record) {
        fillRequiredFields(record);
        Database.DMLOptions dml = new Database.DMLOptions();
        dml.DuplicateRuleHeader.allowSave = true;
        dml.DuplicateRuleHeader.runAsCurrentUser = true;
        Database.SaveResult r = Database.insert(record, dml);
        if (!r.isSuccess()) {
            throw new DmlException(r.getErrors()[0].getMessage());
        }
    }

    public static String fieldOrFallback(String preferred, String fallback) {
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.Contact.fields.getMap();
        return fields.containsKey(preferred.toLowerCase()) ? preferred : fallback;
    }

    public static Boolean isApproved(Id contactId, B2BAccountAdminService.FieldConfig cfg) {
        Contact c = Database.query('SELECT ' + cfg.statusField + ' FROM Contact WHERE Id = :contactId LIMIT 1');
        String v = (String) c.get(cfg.statusField);
        return v != null && v == cfg.approvedValue;
    }

    public static void approve(Id contactId, B2BAccountAdminService.FieldConfig cfg) {
        Contact c = new Contact(Id = contactId);
        c.put(cfg.statusField, cfg.approvedValue);
        update c;
    }

    /**
     * The service checks FLS via describe before writing a configured field.
     * Tests that run in system context (no runAs) skip when the running user
     * lacks edit access to the repo's Contact fields.
     */
    public static Boolean canEditPanelFields() {
        return Schema.SObjectType.Contact.fields.Is_Account_Admin__c.isUpdateable()
            && Schema.SObjectType.Contact.fields.Can_View_All_Orders__c.isUpdateable()
            && Schema.SObjectType.Contact.fields.Is_Finance_User__c.isUpdateable()
            && hasStatusConfig();
    }

    public static Boolean flag(Id contactId, String field) {
        Contact c = Database.query('SELECT ' + field + ' FROM Contact WHERE Id = :contactId LIMIT 1');
        return (Boolean) c.get(field) == true;
    }

    public static Profile findCommunityProfile() {
        List<Profile> ps = [
            SELECT Id, Name, UserType FROM Profile
            WHERE UserType IN ('CspLitePortal','PowerCustomerSuccess','PowerPartner','CustomerSuccess')
            LIMIT 1
        ];
        return ps.isEmpty() ? null : ps[0];
    }

    public static Account newAccount(String name) {
        Account a = new Account(Name = name);
        fillRequiredFields(a);
        insert a;
        return a;
    }

    public static Contact newContact(Id accountId, String firstName, String lastName, Boolean isAdmin) {
        Contact c = new Contact(
            AccountId = accountId,
            FirstName = firstName,
            LastName  = lastName,
            Email     = (firstName + '.' + lastName + '@example.invalid').toLowerCase(),
            Is_Account_Admin__c = isAdmin
        );
        return insertContact(c);
    }

    /** Inserts a Contact after filling any custom fields the org marks as required. */
    public static Contact insertContact(Contact c) {
        fillRequiredFields(c);
        insert c;
        return c;
    }

    /*
     * Org-required custom fields.
     *
     * The target org can make custom fields required at the field level
     * (for example Contact.Associated_DRI_Companies__c) that this repo does not
     * own. Field-level required fields are enforced on every DML, including
     * DML in tests, so fixtures that only set the panel's own fields fail with
     * REQUIRED_FIELD_MISSING. Rather than hard-coding a field name that only
     * exists in one org (which would not compile in an org without it), the
     * fixtures discover required custom fields by describe and fill each empty
     * one with a valid sample value for its type.
     *
     * Required fields per object are cached for the transaction: the describe
     * scan is O(F) over the object's fields once, then O(R) per record for the
     * R required fields.
     */
    private static Map<Schema.SObjectType, List<Schema.DescribeFieldResult>> requiredFieldCache =
        new Map<Schema.SObjectType, List<Schema.DescribeFieldResult>>();

    /** Custom fields that must have a value on insert and that the database will not default. */
    public static List<Schema.DescribeFieldResult> requiredCustomFields(Schema.SObjectType objectType) {
        List<Schema.DescribeFieldResult> cached = requiredFieldCache.get(objectType);
        if (cached != null) {
            return cached;
        }
        List<Schema.DescribeFieldResult> required = new List<Schema.DescribeFieldResult>();
        for (Schema.SObjectField f : objectType.getDescribe().fields.getMap().values()) {
            Schema.DescribeFieldResult d = f.getDescribe();
            if (d.isCustom() && !d.isNillable() && !d.isDefaultedOnCreate()
                && !d.isCalculated() && !d.isAutoNumber()) {
                required.add(d);
            }
        }
        requiredFieldCache.put(objectType, required);
        return required;
    }

    /**
     * Fills every empty required custom field on the record with a sample
     * value. Fields the caller already set are left alone. A field whose type
     * has no safe generic value (a lookup to an object other than Account or
     * User, for example) is left empty, so the insert fails with the org's
     * own REQUIRED_FIELD_MISSING message naming the field.
     */
    public static void fillRequiredFields(SObject record) {
        if (record == null) {
            return;
        }
        for (Schema.DescribeFieldResult d : requiredCustomFields(record.getSObjectType())) {
            if (record.get(d.getName()) != null) {
                continue;
            }
            Object value = sampleValue(d);
            if (value != null) {
                record.put(d.getName(), value);
            }
        }
    }

    /** Stops a required Account-to-Account lookup from building fixtures forever. */
    private static Boolean buildingAccountFixture = false;

    private static Object sampleValue(Schema.DescribeFieldResult d) {
        switch on d.getType() {
            when PICKLIST, MULTIPICKLIST {
                for (Schema.PicklistEntry e : d.getPicklistValues()) {
                    if (e.isActive()) {
                        return e.getValue();
                    }
                }
                return null;
            }
            when STRING, TEXTAREA, PHONE, ENCRYPTEDSTRING {
                Integer maxLength = d.getLength();
                return maxLength > 0 ? 'Test'.left(maxLength) : 'Test';
            }
            when EMAIL {
                return 'required.field@example.invalid';
            }
            when URL {
                return 'https://example.invalid';
            }
            when BOOLEAN {
                return false;
            }
            when INTEGER {
                return 0;
            }
            when DOUBLE, CURRENCY, PERCENT {
                return 0.0;
            }
            when DATE {
                return Date.today();
            }
            when DATETIME {
                return System.now();
            }
            when TIME {
                return Time.newInstance(0, 0, 0, 0);
            }
            when REFERENCE {
                for (Schema.SObjectType target : d.getReferenceTo()) {
                    if (target == User.SObjectType) {
                        return UserInfo.getUserId();
                    }
                    if (target == Account.SObjectType && !buildingAccountFixture) {
                        buildingAccountFixture = true;
                        Account fixture = new Account(Name = 'Required Field Fixture');
                        fillRequiredFields(fixture);
                        try {
                            insert fixture;
                        } finally {
                            buildingAccountFixture = false;
                        }
                        return fixture.Id;
                    }
                }
                return null;
            }
            when else {
                return null;
            }
        }
    }

    /**
     * Returns a User linked to the given contact, or null when the org isn't
     * configured to let Apex create community users (no community profile,
     * or the "Allow using standard external profiles for self-registration,
     * user creation and login" Digital Experiences setting is off).
     * Callers should skip the rest of the test when this returns null so the
     * suite stays portable across orgs.
     */
    public static User newCommunityUser(Id contactId, String uniqSuffix) {
        Profile p = findCommunityProfile();
        if (p == null) {
            return null;
        }
        Contact c = [SELECT FirstName, LastName, Email FROM Contact WHERE Id = :contactId LIMIT 1];
        User u = new User(
            ContactId         = contactId,
            ProfileId         = p.Id,
            FirstName         = c.FirstName,
            LastName          = c.LastName,
            Email             = c.Email,
            Username          = c.Email + '.' + uniqSuffix + '.b2btest',
            Alias             = (c.FirstName == null ? 't' : c.FirstName.left(1)) + c.LastName.left(4),
            CommunityNickname = 'nick' + uniqSuffix,
            TimeZoneSidKey    = 'America/Los_Angeles',
            LocaleSidKey      = 'en_US',
            EmailEncodingKey  = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            IsActive          = true
        );
        try {
            insert u;
            return u;
        } catch (DmlException e) {
            // Common when the org hasn't enabled "Allow using standard
            // external profiles for self-registration, user creation and
            // login" under Digital Experiences > Settings. Treat as a soft
            // skip so tests pass regardless of org config.
            System.debug(LoggingLevel.WARN,
                'Skipping community user creation in test: ' + e.getMessage());
            return null;
        }
    }

    public static void assignPermSet(Id userId, String apiName) {
        List<PermissionSet> sets = [SELECT Id FROM PermissionSet WHERE Name = :apiName LIMIT 1];
        if (sets.isEmpty()) return;
        insert new PermissionSetAssignment(
            AssigneeId = userId, PermissionSetId = sets[0].Id
        );
    }
}
