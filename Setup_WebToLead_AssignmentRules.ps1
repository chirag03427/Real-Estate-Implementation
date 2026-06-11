# =============================================================================
# JLL x Rethink CRM - Web-to-Lead + Assignment Rules
# These components CANNOT be deployed via CLI - they are UI-only in Salesforce.
# Run this script to see the exact steps to set them up.
# =============================================================================

Write-Host ""
Write-Host "====================================================" -ForegroundColor Cyan
Write-Host "  WEB-TO-LEAD SETUP (UI Steps)"                       -ForegroundColor Cyan
Write-Host "====================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "STEP 1: Enable Web-to-Lead" -ForegroundColor Yellow
Write-Host "  Setup -> search 'Web-to-Lead' -> Web-to-Lead -> Edit"
Write-Host "  Check: Enable Web-to-Lead"
Write-Host "  Default Lead Creator: select your admin user"
Write-Host "  Default Response Template: leave blank for now"
Write-Host "  Click Save"
Write-Host ""
Write-Host "STEP 2: Create the Web-to-Lead Form" -ForegroundColor Yellow
Write-Host "  Setup -> Web-to-Lead -> Create Web-to-Lead Form"
Write-Host "  Add these fields to the form:"
Write-Host "    - First Name"
Write-Host "    - Last Name"
Write-Host "    - Email"
Write-Host "    - Phone"
Write-Host "    - Company (Company Name)"
Write-Host "    - City"
Write-Host "    - Preferred_Location__c (Preferred Location)"
Write-Host "    - Required_Area_sqft__c (Required Area)"
Write-Host "    - Monthly_Budget__c (Monthly Budget)"
Write-Host "    - Property_Type__c (Property Type)"
Write-Host "    - Timeline__c (Timeline)"
Write-Host "  Return URL: https://www.yourwebsite.com/thank-you"
Write-Host "  Click Generate"
Write-Host ""
Write-Host "STEP 3: Paste HTML on website" -ForegroundColor Yellow
Write-Host "  Copy the generated HTML code"
Write-Host "  Paste it in your website contact page HTML"
Write-Host "  Every form submission = 1 new Lead in Salesforce automatically"
Write-Host ""
Write-Host "====================================================" -ForegroundColor Cyan
Write-Host "  LEAD ASSIGNMENT RULES SETUP (UI Steps)"             -ForegroundColor Cyan
Write-Host "====================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "STEP 1: Create Assignment Rule" -ForegroundColor Yellow
Write-Host "  Setup -> Lead Assignment Rules -> New"
Write-Host "  Rule Name: JLL CRE Lead Assignment"
Write-Host "  Check: Set as Default"
Write-Host "  Click Save"
Write-Host ""
Write-Host "STEP 2: Add Rule Entries (one per city/broker)" -ForegroundColor Yellow
Write-Host "  Click the rule name -> New (Rule Entry)"
Write-Host ""
Write-Host "  Entry 1 - Delhi NCR:"
Write-Host "    Order: 1"
Write-Host "    Criteria: Lead: City EQUALS Gurgaon"
Write-Host "    Assign To: [select Delhi NCR broker user]"
Write-Host "    Email Template: select any standard template"
Write-Host ""
Write-Host "  Entry 2 - Mumbai:"
Write-Host "    Order: 2"
Write-Host "    Criteria: Lead: City EQUALS Mumbai"
Write-Host "    Assign To: [select Mumbai broker user]"
Write-Host "    Email Template: select any standard template"
Write-Host ""
Write-Host "  Entry 3 - Bangalore:"
Write-Host "    Order: 3"
Write-Host "    Criteria: Lead: City EQUALS Bangalore"
Write-Host "    Assign To: [select Bangalore broker user]"
Write-Host "    Email Template: select any standard template"
Write-Host ""
Write-Host "  Entry 4 - Default (catch-all):"
Write-Host "    Order: 4"
Write-Host "    Criteria: Lead: City NOT EQUAL TO [leave blank]"
Write-Host "    Assign To: [select your default/admin user]"
Write-Host ""
Write-Host "STEP 3: How it works" -ForegroundColor Yellow
Write-Host "  When a new Lead comes in via Web-to-Lead form:"
Write-Host "  - City = Gurgaon -> assigned to Delhi NCR broker"
Write-Host "  - City = Mumbai  -> assigned to Mumbai broker"
Write-Host "  - City = Bangalore -> assigned to Bangalore broker"
Write-Host "  - Any other city -> assigned to default user"
Write-Host "  Broker gets instant email notification"
Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  DONE - Follow the steps above in Salesforce UI"     -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
