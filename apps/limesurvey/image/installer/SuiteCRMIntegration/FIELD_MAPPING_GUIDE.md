# Field Mapping Quick Reference Guide (v2.1)

## Overview

This guide explains how to configure per-question field mappings in LimeSurvey to automatically create records in SuiteCRM when surveys are completed.

**Version 2.1** uses a **per-question mapping approach**: each survey question can fill one or more SuiteCRM fields, each with an optional transformation rule. This replaces the previous JSON-based field mapping configuration.

## How Per-Question Mapping Works

In version 2.1 of the plugin, each question has a custom attribute that holds the SuiteCRM fields it fills:

1. **Edit any question** in your survey, in the classic question editor. LimeSurvey 7 opens its new editor by default, and the new editor does not show the section. To switch, open the menu under your name at the top right, choose the entry for the new editor and pick "Classic"
2. **Scroll to the "SuiteCRM Integration" section** in question settings
3. **Select the CRM field** from the dropdown (e.g., `Leads: first_name`, `Leads: email1`)
4. **Save the question**

The plugin automatically:
- Fetches available CRM fields from SuiteCRM via the API
- Caches field definitions for performance
- Shows field labels and types in the dropdown
- Keeps the mapping on the question (its attribute `suitecrm_mappings_json`), which is what a sync reads

The plugin's own table, `lime_survey_crm_mappings`, holds a copy of mappings. A new Customer Kit's install fills it with the demo survey's mappings, the AI Assistant's `crm-link.sh map` writes it, and the plugin updates it when you save a question in the question editor. A sync never reads it.

The plugin writes to Leads and Cases only, and only to fields that SuiteCRM lists for them. It refuses a mapping to anything else, when the mapping is saved and again when a response is sent.

## Example: Setting Up a Contact Form

### Step 1: Create Survey Questions

Create questions with meaningful codes:
- `firstName` - Short text for first name
- `lastName` - Short text for last name
- `email` - Short text with email validation
- `phone` - Short text for phone number
- `company` - Short text for company name
- `description` - Long text for message/inquiry

### Step 2: Configure Field Mappings

For each question, set the SuiteCRM field mapping:

| Question Code | Question Text | SuiteCRM Field |
|---------------|---------------|----------------|
| firstName | First Name | Leads: first_name |
| lastName | Last Name | Leads: last_name |
| email | Email Address | Leads: email1 |
| phone | Phone Number | Leads: phone_work |
| company | Company | Leads: account_name |
| description | How can we help? | Leads: description |

### Step 3: Enable Survey Integration

1. Go to **Survey Settings** → **Plugin Settings**
2. Enable **SuiteCRM Integration for this survey**
3. Save settings

## Available Lead Fields

| SuiteCRM Field | Description | Type | Required |
|----------------|-------------|------|----------|
| `first_name` | First Name | String | No |
| `last_name` | Last Name | String | **Yes** |
| `email1` | Primary Email | Email | No |
| `phone_work` | Work Phone | Phone | No |
| `phone_mobile` | Mobile Phone | Phone | No |
| `title` | Job Title | String | No |
| `account_name` | Company Name | String | No |
| `description` | Description/Notes | Text | No |
| `lead_source` | Lead Source | Enum | No |
| `status` | Status | Enum | No |
| `refered_by` | Referred By | String | No |
| `website` | Website | URL | No |
| `do_not_call` | Do Not Call | Boolean | No |

## Case Field Mappings

To create Cases instead of (or in addition to) Leads, map questions to Case fields:

| Question Code | Question Text | SuiteCRM Field |
|---------------|---------------|----------------|
| subject | Issue Subject | Cases: name |
| details | Issue Description | Cases: description |
| urgency | Priority Level | Cases: priority |

### Available Case Fields

| SuiteCRM Field | Description | Type | Required |
|----------------|-------------|------|----------|
| `name` | Case Subject | String | **Yes** |
| `description` | Full Description | Text | No |
| `priority` | Priority | Enum | No |
| `status` | Status | Enum | No |
| `state` | State | Enum | No |
| `type` | Case Type | Enum | No |
| `resolution` | Resolution | Text | No |
| `work_log` | Work Log | Text | No |

### Priority Values

- `High`
- `Medium` (default)
- `Low`

### Status Values

- `New` (default)
- `Assigned`
- `Closed`
- `Pending Input`
- `Rejected`
- `Duplicate`

### State Values

- `Open` (default)
- `Closed`

## Advanced Mapping Techniques

### Computed/Hidden Questions

You can use LimeSurvey's expression manager to create hidden questions that compute values based on other answers, then map those hidden questions to CRM fields.

Example:
1. Create a hidden question with code `Q_COMPUTED_PRIORITY`
2. Set its expression to: `{if(Q_URGENCY == 'urgent', 'High', 'Medium')}`
3. Map `Q_COMPUTED_PRIORITY` → `Cases: priority`

### Multiple Choice Questions

For list questions (radio buttons or a dropdown), a list field gets the selected option's code, and a text field its
text. A multiple choice question (check boxes) reaches only a multienum field or a text field, and an array only a
text field: the plugin's README says what each field type takes.

Example:
- Question Type: Radio buttons
- Options: High (H), Medium (M), Low (L)
- Map to: `Cases: priority`

**Tip**: Ensure option codes match SuiteCRM's expected enum values.

### Long Text Questions

Long text responses work well with description/text fields:
- Map feedback questions → `Leads: description`
- Map issue details → `Cases: description`

### Email Validation

Enable email validation on email questions to ensure valid addresses are sent to SuiteCRM.

## Common Mapping Patterns

### Customer Feedback Survey → Lead

| Question | Maps To |
|----------|---------|
| Name | Leads: first_name |
| Surname | Leads: last_name |
| Email | Leads: email1 |
| Phone | Leads: phone_work |
| Company | Leads: account_name |
| Feedback | Leads: description |

### Support Request Survey → Case

| Question | Maps To |
|----------|---------|
| Issue Title | Cases: name |
| Issue Description | Cases: description |
| Urgency | Cases: priority |

### Product Interest Survey → Lead

| Question | Maps To |
|----------|---------|
| First Name | Leads: first_name |
| Last Name | Leads: last_name |
| Email | Leads: email1 |
| Mobile Phone | Leads: phone_mobile |
| Company Name | Leads: account_name |
| Product Interest | Leads: description |

## Validation Tips

1. **Test Your Mapping**: Always test with a sample survey response before going live
2. **Required Fields**: Ensure `last_name` (for Leads) or `name` (for Cases) are mapped
3. **Data Types**: Ensure survey question types match expected CRM field types
4. **Enable Debug Mode**: The plugin then writes what it does to `tmp/runtime/suitecrm_integration.log` in LimeSurvey's folder. The log holds counts and ids, never answers. For a sync that failed, the survey's sync log shows what was sent

## Troubleshooting

### Issue: Records not created

**Check:**
- Is the survey enabled for SuiteCRM integration?
- Are required fields mapped (last_name for Leads, name for Cases)?
- Is the plugin enabled globally?
- Is there a `partial` row in the sync log for that response? Then no answer of the lead or case arrived: a rule left nothing (split_middle of a name of two words, for example), or a field's type didn't read the answer (a multiple choice mapped to a list field). Its message says which. Map one more field of that module, change the rule, or map the question to a field of another type.
- With debug mode on, read the debug log: `docker exec <container> cat /var/www/html/tmp/runtime/suitecrm_integration.log`

### Issue: Wrong data in CRM fields

**Check:**
- Are the correct questions mapped to CRM fields?
- Do multiple choice values match SuiteCRM's expected enum values?
- For a sync that failed, the `lime_survey_crm_sync_log` table has what was sent and the error message

### Issue: Some fields empty in CRM

**Check:**
- Are those questions required in the survey?
- Are respondents actually filling them out?
- Does the mapping's rule leave nothing of the answer? split_middle does so for one or two words, email_domain for an address that ends in @, email_local for one that starts with @, and trim for spaces only.
- Does another question's auto-generate rule fill the field? Its value stands alone in the field, and no other answer arrives there.
- Check the sync log table: `SELECT * FROM lime_survey_crm_sync_log ORDER BY id DESC LIMIT 5;`

## Database Tables (v2.1)

The plugin uses two database tables:

### `lime_survey_crm_mappings`
A copy of questions' mappings, filled at a new Customer Kit's install, by the AI Assistant's `crm-link.sh map`, and when a question is saved in the question editor. A sync reads the question's own attribute, not this table:
```sql
SELECT * FROM lime_survey_crm_mappings WHERE survey_id = YOUR_SURVEY_ID;
```

### `lime_survey_crm_sync_log`
Logs every sync attempt. A failed one keeps what was sent and the error message. One that worked keeps the record's id only. A `partial` row is a lead or a case that was not made, because none of its answers arrived in a field: a mapping's rule left nothing, or the field's type in SuiteCRM didn't take the answer. It names each question and field, and the rule or the type, and keeps no answer. The plugin removes rows older than 90 days:
```sql
SELECT id, response_id, crm_module, crm_record_id, sync_status, synced_at
FROM lime_survey_crm_sync_log ORDER BY id DESC LIMIT 10;
```

## Example: Complete Integration Setup

### Step 1: Create Survey Questions
| Code | Question | Type |
|------|----------|------|
| firstName | First Name | Short text |
| lastName | Last Name | Short text |
| email | Email | Short text (email validation) |
| phone | Phone | Short text |
| company | Company | Short text |
| message | How can we help? | Long text |

### Step 2: Configure Field Mappings
For each question, select the SuiteCRM field in question settings:
| Question | SuiteCRM Field |
|----------|----------------|
| firstName | Leads: first_name |
| lastName | Leads: last_name |
| email | Leads: email1 |
| phone | Leads: phone_work |
| company | Leads: account_name |
| message | Leads: description |

### Step 3: Enable Survey Integration
Go to **Survey Settings** → **Plugin Settings** → Enable SuiteCRM Integration

### Result in SuiteCRM
When a survey is completed, a new Lead is created with:
- First Name: [firstName response]
- Last Name: [lastName response]
- Email: [email response]
- Work Phone: [phone response]
- Company: [company response]
- Description: [message response]
