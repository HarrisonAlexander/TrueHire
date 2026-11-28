# TrueHire data, read-only: the Catalog and v1's Requisitions (core\TrueHireData.ps1).

Register-ThRoute GET '^/api/catalog$' {
    param($Http)
    try { Send-ThJson $Http 200 @{ categories = (Get-ThCatalogCategories) } }
    catch { Send-ThJson $Http 500 @{ error = "$($_.Exception.Message)" } }
}

Register-ThRoute GET '^/api/requisitions$' {
    param($Http)
    Send-ThJson $Http 200 (Get-ThRequisitions)
}
