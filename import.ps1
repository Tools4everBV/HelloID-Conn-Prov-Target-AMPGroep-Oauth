#################################################
# HelloID-Conn-Prov-Target-AMPGroep-Oauth-Import
# PowerShell V2
#################################################

# Enable TLS1.2
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12

#region functions
function Resolve-AMPGroepError {
    [CmdletBinding()]
    param (
        [object]
        $ErrorObject
    )
    process {
        $httpErrorObj = [PSCustomObject]@{
            ScriptLineNumber = $ErrorObject.InvocationInfo.ScriptLineNumber
            Line             = $ErrorObject.InvocationInfo.Line
            ErrorDetails     = $ErrorObject.Exception.Message
            FriendlyMessage  = $ErrorObject.Exception.Message
        }
        if (-not [string]::IsNullOrEmpty($ErrorObject.ErrorDetails.Message)) {
            $httpErrorObj.ErrorDetails = $ErrorObject.ErrorDetails.Message
        }
        elseif ($ErrorObject.Exception.GetType().FullName -eq 'System.Net.WebException') {
            if ($null -ne $ErrorObject.Exception.Response) {
                $streamReaderResponse = [System.IO.StreamReader]::new($ErrorObject.Exception.Response.GetResponseStream()).ReadToEnd()
                if (-not [string]::IsNullOrEmpty($streamReaderResponse)) {
                    $httpErrorObj.ErrorDetails = $streamReaderResponse
                }
            }
        }
        try {
            $errorDetailsObject = ($httpErrorObj.ErrorDetails | ConvertFrom-Json -ErrorAction Stop)
            # Error shapes: { errors, message, status } (400/401/403/404/5XX), { errors: { field: [..] }, message, code } (422)
            # and { message, error, error_description, hint } (token endpoint)
            $messages = [System.Collections.Generic.List[string]]::new()
            if (-not [string]::IsNullOrEmpty($errorDetailsObject.message)) {
                $messages.Add("$($errorDetailsObject.message)")
            }
            # An empty errors array ([]) is skipped, only an errors object holds details
            if ($errorDetailsObject.errors -is [PSCustomObject]) {
                foreach ($errorProperty in $errorDetailsObject.errors.PSObject.Properties) {
                    $messages.Add("$($errorProperty.Name): $(@($errorProperty.Value) -join ', ')")
                }
            }
            if (-not [string]::IsNullOrEmpty($errorDetailsObject.error_description)) {
                $messages.Add("$($errorDetailsObject.error_description)")
            }
            elseif (-not [string]::IsNullOrEmpty($errorDetailsObject.error)) {
                $messages.Add("$($errorDetailsObject.error)")
            }
            if (-not [string]::IsNullOrEmpty($errorDetailsObject.hint)) {
                $messages.Add("Hint: $($errorDetailsObject.hint)")
            }
            if ($messages.Count -gt 0) {
                $httpErrorObj.FriendlyMessage = $messages -join ' | '
            }
            else {
                $httpErrorObj.FriendlyMessage = $httpErrorObj.ErrorDetails
            }
        }
        catch {
            # The response is not JSON. An HTML error page (for example HTTP 429 Too Many Requests) is replaced by the exception message to keep the audit log within its size limit
            if ("$($httpErrorObj.ErrorDetails)".TrimStart().StartsWith('<')) {
                $httpErrorObj.ErrorDetails = $ErrorObject.Exception.Message
            }
            $httpErrorObj.FriendlyMessage = $httpErrorObj.ErrorDetails
        }
        Write-Output $httpErrorObj
    }
}
function Invoke-AMPGroepRestMethod {
    [CmdletBinding()]
    param (
        [string]
        $Uri,

        [string]
        $Method,

        [object]
        $Headers,

        [string]
        $ContentType,

        [object]
        $Body,

        [int]
        $MaxRetries = 5,

        [int]
        $DefaultWaitSeconds = 10
    )
    $splatRestMethodParams = @{}
    foreach ($parameterName in @('Uri', 'Method', 'Headers', 'ContentType', 'Body')) {
        if ($PSBoundParameters.ContainsKey($parameterName)) {
            $splatRestMethodParams[$parameterName] = $PSBoundParameters[$parameterName]
        }
    }
    $retryCount = 0
    while ($true) {
        try {
            return Invoke-RestMethod @splatRestMethodParams
        }
        catch {
            $errorRecord = $_
            $isRateLimited = [int]$errorRecord.Exception.Response.StatusCode -eq 429
            if ($isRateLimited) {
                # Log the rate limit headers of every 429 response
                $responseHeaders = $errorRecord.Exception.Response.Headers
                $rateLimitHeaders = [ordered]@{}
                foreach ($headerName in @('x-ratelimit-reset', 'retry-after', 'x-ratelimit-remaining', 'x-ratelimit-limit')) {
                    $rateLimitHeaders[$headerName] = "$($responseHeaders[$headerName])".Trim()
                }
                Write-Warning "Rate limit reached (HTTP 429) for [$Method $Uri]. x-ratelimit-reset: [$($rateLimitHeaders['x-ratelimit-reset'])], retry-after: [$($rateLimitHeaders['retry-after'])], x-ratelimit-remaining: [$($rateLimitHeaders['x-ratelimit-remaining'])], x-ratelimit-limit: [$($rateLimitHeaders['x-ratelimit-limit'])]"
            }
            if ((-not $isRateLimited) -or ($retryCount -ge $MaxRetries)) {
                # Rethrow so the error points to the calling line in the script
                $PSCmdlet.ThrowTerminatingError($errorRecord)
            }
            # Wait the number of seconds from the retry-after header before the next call
            $waitSeconds = $DefaultWaitSeconds
            $retryAfterSeconds = 0
            if ([int]::TryParse($rateLimitHeaders['retry-after'], [ref]$retryAfterSeconds)) {
                $waitSeconds = $retryAfterSeconds
            }
            $retryCount++
            Write-Information "Rate limit reached (HTTP 429). Waiting $waitSeconds seconds before retry $retryCount of $MaxRetries"
            Start-Sleep -Seconds $waitSeconds
        }
    }
}
#endregion

try {
    Write-Information 'Starting AMPGroep account entitlement import'

    $splatTokenParams = @{
        Uri         = "$($actionContext.Configuration.BaseUrl)/oauth/token"
        Method      = 'POST'
        ContentType = 'application/json'
        Body        = @{
            client_id     = $actionContext.Configuration.ClientId
            client_secret = $actionContext.Configuration.ClientSecret
            grant_type    = 'client_credentials'
            scope         = 'user.query user.manage'
        } | ConvertTo-Json
    }
    $accessToken = (Invoke-AMPGroepRestMethod @splatTokenParams).access_token
    $headers = @{
        Authorization = "Bearer $($accessToken)"
        Accept        = 'application/json'
    }

    # The API returns all users (active and inactive) in one response, there is no pagination
    $splatGetUsersParams = @{
        Uri     = "$($actionContext.Configuration.BaseUrl)/api/hello-id/users"
        Method  = 'GET'
        Headers = $headers
    }
    $response = Invoke-AMPGroepRestMethod @splatGetUsersParams

    foreach ($importedAccount in $response.data) {
        # Making sure only fieldMapping fields are imported, employeeId is always included
        $data = @{}
        foreach ($field in $actionContext.ImportFields) {
            $data[$field] = $importedAccount.$field
        }
        $data['employeeId'] = "$($importedAccount.employeeId)"

        # Make sure the displayName has a value
        $displayName = (@($importedAccount.firstName, $importedAccount.middleName, $importedAccount.lastName) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join ' '
        if ([string]::IsNullOrWhiteSpace($displayName)) {
            $displayName = "$($importedAccount.employeeId)"
        }

        # Make sure the userName has a value
        $userName = "$($importedAccount.email)"
        if ([string]::IsNullOrWhiteSpace($userName)) {
            $userName = "$($importedAccount.employeeId)"
        }

        # Return the result
        Write-Output @{
            AccountReference = "$($importedAccount.employeeId)"
            DisplayName      = $displayName.Substring(0, [Math]::Min($displayName.Length, 100))
            UserName         = $userName.Substring(0, [Math]::Min($userName.Length, 100))
            Enabled          = ($importedAccount.active -eq $true)
            Data             = $data
        }
    }
    Write-Information 'AMPGroep account entitlement import completed'
}
catch {
    $ex = $PSItem
    if ($($ex.Exception.GetType().FullName -eq 'Microsoft.PowerShell.Commands.HttpResponseException') -or
        $($ex.Exception.GetType().FullName -eq 'System.Net.WebException')) {
        $errorObj = Resolve-AMPGroepError -ErrorObject $ex
        Write-Warning "Error at Line '$($errorObj.ScriptLineNumber)': $($errorObj.Line). Error: $($errorObj.ErrorDetails)"
        Write-Error "Could not import AMPGroep account entitlements. Error: $($errorObj.FriendlyMessage)"
    }
    else {
        Write-Warning "Error at Line '$($ex.InvocationInfo.ScriptLineNumber)': $($ex.InvocationInfo.Line). Error: $($ex.Exception.Message)"
        Write-Error "Could not import AMPGroep account entitlements. Error: $($ex.Exception.Message)"
    }
}
