#################################################
# HelloID-Conn-Prov-Target-AMPGroep-Oauth-Create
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
# Slows requests down before the rate limit is reached, so that the follow-up actions also stay within the maximum action time and do not receive HTTP 429
function Wait-AMPGroepRateLimit {
    [CmdletBinding()]
    param (
        [object]
        $ResponseHeaders,

        [string]
        $Endpoint,

        [string]
        $RateLimitBudget,

        [int]
        $RateLimitThresholdPercent,

        [int]
        $MaxActionSeconds
    )
    if ([string]::IsNullOrEmpty($ResponseHeaders['X-RateLimit-Limit'])) {
        return
    }
    $limit = [int]$ResponseHeaders['X-RateLimit-Limit']
    $script:rateLimitState.Limits[$Endpoint] = $limit
    $budgetLimit = $script:rateLimitState.Limits[$RateLimitBudget]

    # Step 1: calculate how many requests are left in the budget that must stay available
    # The token endpoint and the API share one counter, so (limit - remaining) is the number of used requests for both
    $budgetRemaining = $budgetLimit - ($limit - [int]$ResponseHeaders['X-RateLimit-Remaining'])
    if ((-not $budgetLimit) -or ($budgetRemaining -gt ($budgetLimit * $RateLimitThresholdPercent / 100))) {
        return
    }

    # Step 2: calculate the wait. The limit applies per 60 seconds: the fewer requests left, the longer the wait
    $waitSeconds = [Math]::Ceiling(60 / [Math]::Max($budgetRemaining, 1))
    if ($MaxActionSeconds -gt 0) {
        $waitSeconds = [Math]::Min($waitSeconds, [Math]::Floor($MaxActionSeconds - $script:rateLimitState.Stopwatch.Elapsed.TotalSeconds))
    }
    if ($waitSeconds -gt 0) {
        Write-Information "Rate limit budget [$RateLimitBudget] almost used: [$budgetRemaining] of [$budgetLimit] requests left. Waiting $waitSeconds seconds"
        Start-Sleep -Seconds $waitSeconds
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
        $MaxRetries = 1,

        [int]
        $DefaultWaitSeconds = 10,

        [ValidateSet('Token', 'Api')]
        [string]
        $RateLimitBudget = 'Token',

        [int]
        $RateLimitThresholdPercent = 10,

        # 0 means no maximum
        [int]
        $MaxActionSeconds = 25
    )
    $splatWebRequestParams = @{}
    foreach ($parameterName in @('Uri', 'Method', 'Headers', 'ContentType', 'Body')) {
        if ($PSBoundParameters.ContainsKey($parameterName)) {
            $splatWebRequestParams[$parameterName] = $PSBoundParameters[$parameterName]
        }
    }
    $endpoint = 'Api'
    if ($Uri -like '*/oauth/token') {
        $endpoint = 'Token'
    }
    $response = $null
    $retryCount = 0
    while ($null -eq $response) {
        try {
            $response = Invoke-WebRequest @splatWebRequestParams -UseBasicParsing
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
                $PSCmdlet.ThrowTerminatingError($errorRecord)
            }
            # Wait the number of seconds from the retry-after header before the next call
            $waitSeconds = $DefaultWaitSeconds
            $retryAfterSeconds = 0
            if ([int]::TryParse($rateLimitHeaders['retry-after'], [ref]$retryAfterSeconds)) {
                $waitSeconds = $retryAfterSeconds
            }
            if (($MaxActionSeconds -gt 0) -and (($script:rateLimitState.Stopwatch.Elapsed.TotalSeconds + $waitSeconds) -gt $MaxActionSeconds)) {
                Write-Warning "Rate limit reached (HTTP 429). Waiting $waitSeconds seconds would exceed the maximum action time of $MaxActionSeconds seconds, no retry"
                $PSCmdlet.ThrowTerminatingError($errorRecord)
            }
            $retryCount++
            Write-Information "Rate limit reached (HTTP 429). Waiting $waitSeconds seconds before retry $retryCount of $MaxRetries"
            Start-Sleep -Seconds $waitSeconds
        }
    }

    # Wait before the budget runs out, so the next request (or the token request of the next action) does not receive HTTP 429
    Wait-AMPGroepRateLimit -ResponseHeaders $response.Headers -Endpoint $endpoint -RateLimitBudget $RateLimitBudget -RateLimitThresholdPercent $RateLimitThresholdPercent -MaxActionSeconds $MaxActionSeconds

    $content = [System.Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray())
    if ([string]::IsNullOrWhiteSpace($content)) {
        return $null
    }
    return ($content | ConvertFrom-Json)
}
#endregion

try {
    # Rate limit state of this action, used by Invoke-AMPGroepRestMethod
    $script:rateLimitState = [PSCustomObject]@{
        Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        Limits    = @{}
    }

    # Initial Assignments
    $outputContext.AccountReference = 'Currently not available'
    $correlatedAccount = $null

    if ([string]::IsNullOrEmpty($($actionContext.Data.employeeId))) {
        throw 'The mapping field [employeeId] is empty. Please make sure it is correctly mapped'
    }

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

    # Validate correlation configuration
    if ($actionContext.CorrelationConfiguration.Enabled) {
        $correlationField = $actionContext.CorrelationConfiguration.AccountField
        $correlationValue = $actionContext.CorrelationConfiguration.PersonFieldValue

        if ([string]::IsNullOrEmpty($($correlationField))) {
            throw 'Correlation is enabled but not configured correctly'
        }
        if ([string]::IsNullOrEmpty($($correlationValue))) {
            throw 'Correlation is enabled but [accountFieldValue] is empty. Please make sure it is correctly mapped'
        }
        if ($correlationField -ne 'employeeId') {
            throw "Correlation is only supported on account field [employeeId]. The configured account correlation field is: [$correlationField]"
        }

        # Determine if a user needs to be [created] or [correlated]
        Write-Information "Verifying if a AMPGroep account exists where $correlationField is: [$correlationValue]"
        $splatGetUserParams = @{
            Uri     = "$($actionContext.Configuration.BaseUrl)/api/hello-id/users/$([System.Uri]::EscapeDataString($correlationValue))"
            Method  = 'GET'
            Headers = $headers
        }
        # The endpoint returns a single user or HTTP 404, so multiple matches are not possible
        try {
            $correlatedAccount = (Invoke-AMPGroepRestMethod @splatGetUserParams).data
        }
        catch {
            if ([int]$_.Exception.Response.StatusCode -ne 404) {
                throw
            }
        }
    }

    if ($null -eq $correlatedAccount) {
        $lifecycleProcess = 'CreateAccount'
    }
    else {
        $lifecycleProcess = 'CorrelateAccount'
    }

    # Process
    switch ($lifecycleProcess) {
        'CreateAccount' {
            if (($actionContext.Data.PSObject.Properties.Name -contains 'email') -and [string]::IsNullOrEmpty($($actionContext.Data.email))) {
                throw 'The mapping field [email] is empty. The email address is required by AMPGroep and is mapped from the Microsoft Active Directory account (mail). Make sure the AD account exists and has a mail address'
            }

            # New accounts are created disabled, the enable action activates the account
            $createBody = $actionContext.Data | Select-Object -Property *
            $createBody | Add-Member -NotePropertyName 'active' -NotePropertyValue $false -Force

            $splatCreateParams = @{
                Uri         = "$($actionContext.Configuration.BaseUrl)/api/hello-id/users"
                Method      = 'POST'
                Headers     = $headers
                ContentType = 'application/json; charset=utf-8'
                Body        = [System.Text.Encoding]::UTF8.GetBytes(($createBody | ConvertTo-Json -Depth 10))
            }

            if (-not($actionContext.DryRun -eq $true)) {
                Write-Information 'Creating and correlating AMPGroep account'
                $createdAccount = (Invoke-AMPGroepRestMethod @splatCreateParams).data

                $outputContext.Data = $createdAccount | Select-Object -Property @($outputContext.Data.PSObject.Properties.Name)
            }
            else {
                Write-Information '[DryRun] Create and correlate AMPGroep account, will be executed during enforcement'
            }

            $outputContext.AccountReference = "$($actionContext.Data.employeeId)"
            $auditLogMessage = "Create account was successful. AccountReference is: [$($outputContext.AccountReference)]"
            break
        }

        'CorrelateAccount' {
            Write-Information 'Correlating AMPGroep account'

            $outputContext.Data = $correlatedAccount | Select-Object -Property @($outputContext.Data.PSObject.Properties.Name)
            $outputContext.AccountReference = "$($correlatedAccount.employeeId)"
            $outputContext.AccountCorrelated = $true
            $auditLogMessage = "Correlated account: [$($outputContext.AccountReference)] on field: [$($correlationField)] with value: [$($correlationValue)]"
            break
        }
    }

    $outputContext.success = $true
    $outputContext.AuditLogs.Add([PSCustomObject]@{
            Action  = $lifecycleProcess
            Message = $auditLogMessage
            IsError = $false
        })
}
catch {
    $outputContext.success = $false
    $ex = $PSItem
    if ($($ex.Exception.GetType().FullName -eq 'Microsoft.PowerShell.Commands.HttpResponseException') -or
        $($ex.Exception.GetType().FullName -eq 'System.Net.WebException')) {
        $errorObj = Resolve-AMPGroepError -ErrorObject $ex
        $auditLogMessage = "Could not create or correlate AMPGroep account. Error: $($errorObj.FriendlyMessage)"
        Write-Warning "Error at Line '$($errorObj.ScriptLineNumber)': $($errorObj.Line). Error: $($errorObj.ErrorDetails)"
    }
    else {
        $auditLogMessage = "Could not create or correlate AMPGroep account. Error: $($ex.Exception.Message)"
        Write-Warning "Error at Line '$($ex.InvocationInfo.ScriptLineNumber)': $($ex.InvocationInfo.Line). Error: $($ex.Exception.Message)"
    }
    $outputContext.AuditLogs.Add([PSCustomObject]@{
            Message = $auditLogMessage
            IsError = $true
        })
}
