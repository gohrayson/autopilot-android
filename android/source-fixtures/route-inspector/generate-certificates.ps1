# Source fixture generation only. No certificate store, installed app or running VPN changes.
$ErrorActionPreference = 'Stop'
$fixtureRoot = $PSScriptRoot
$fixtureAndroidRoot = [System.IO.Path]::GetFullPath((Join-Path $fixtureRoot '..\..'))
$fixtureRaw = Join-Path $fixtureAndroidRoot 'app\src\debug\res\raw'
[System.IO.Directory]::CreateDirectory($fixtureRaw) | Out-Null
$fixtureEncoding = [System.Text.UTF8Encoding]::new($false)
$fixtureBefore = [DateTimeOffset]::new(2025,1,1,0,0,0,[TimeSpan]::Zero)
$fixtureAfter = [DateTimeOffset]::new(2040,1,1,0,0,0,[TimeSpan]::Zero)
$fixtureCaKey = [System.Security.Cryptography.RSA]::Create(2048)
$fixtureLeafKey = [System.Security.Cryptography.RSA]::Create(2048)
$fixtureUntrustedKey = [System.Security.Cryptography.RSA]::Create(2048)
try {
    $fixtureCaRequest = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=Autopilot owned route test CA', $fixtureCaKey, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $fixtureCaRequest.CertificateExtensions.Add([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($true,$false,0,$true))
    $fixtureCaRequest.CertificateExtensions.Add([System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new([System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyCertSign -bor [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::CrlSign,$true))
    $fixtureCa = $fixtureCaRequest.CreateSelfSigned($fixtureBefore,$fixtureAfter)
    try {
        $fixtureLeafRequest = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=route.autopilot.example', $fixtureLeafKey, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $fixtureNames = [System.Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new(); $fixtureNames.AddDnsName('route.autopilot.example'); $fixtureLeafRequest.CertificateExtensions.Add($fixtureNames.Build())
        $fixtureLeafRequest.CertificateExtensions.Add([System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false,$false,0,$true))
        $fixtureEku = [System.Security.Cryptography.OidCollection]::new(); [void]$fixtureEku.Add([System.Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1')); $fixtureLeafRequest.CertificateExtensions.Add([System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($fixtureEku,$false))
        $fixtureLeaf = $fixtureLeafRequest.Create($fixtureCa,$fixtureBefore,$fixtureAfter,[byte[]](1,42,3,4,5,6,7,8,9,10,11,12,13,14,15,16))
        try {
            [System.IO.File]::WriteAllText((Join-Path $fixtureRaw 'route_inspector_fixture_ca.pem'),$fixtureCa.ExportCertificatePem(),$fixtureEncoding)
            [System.IO.File]::WriteAllText((Join-Path $fixtureRoot 'trusted-cert.pem'),$fixtureLeaf.ExportCertificatePem()+"`n"+$fixtureCa.ExportCertificatePem(),$fixtureEncoding)
            [System.IO.File]::WriteAllText((Join-Path $fixtureRoot 'trusted-key.pem'),$fixtureLeafKey.ExportPkcs8PrivateKeyPem(),$fixtureEncoding)
        } finally { $fixtureLeaf.Dispose() }
        $fixtureUntrustedRequest = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=untrusted-route.autopilot.example', $fixtureUntrustedKey, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $fixtureUntrustedNames = [System.Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new(); $fixtureUntrustedNames.AddDnsName('untrusted-route.autopilot.example'); $fixtureUntrustedRequest.CertificateExtensions.Add($fixtureUntrustedNames.Build())
        $fixtureUntrusted = $fixtureUntrustedRequest.CreateSelfSigned($fixtureBefore,$fixtureAfter)
        try {
            [System.IO.File]::WriteAllText((Join-Path $fixtureRoot 'untrusted-cert.pem'),$fixtureUntrusted.ExportCertificatePem(),$fixtureEncoding)
            [System.IO.File]::WriteAllText((Join-Path $fixtureRoot 'untrusted-key.pem'),$fixtureUntrustedKey.ExportPkcs8PrivateKeyPem(),$fixtureEncoding)
        } finally { $fixtureUntrusted.Dispose() }
    } finally { $fixtureCa.Dispose() }
} finally { $fixtureCaKey.Dispose(); $fixtureLeafKey.Dispose(); $fixtureUntrustedKey.Dispose() }
Write-Output 'Generated owned offline TLS source fixtures. CA private key was not persisted.'
