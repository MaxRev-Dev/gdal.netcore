using MaxRev.Gdal.Core;
using OSGeo.GDAL;
using OSGeo.OGR;
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Xunit;
using Xunit.Abstractions;

namespace GdalCore_XUnit
{
    [Collection("Sequential")]
    public class CommonTests
    {
        private readonly ITestOutputHelper _outputHelper;

        public CommonTests(ITestOutputHelper outputHelper)
        {
            _outputHelper = outputHelper;
            GdalBase.ConfigureAll();
        }

        [Fact]
        public void Windows_VsiCurlHttps_UsesSystemCertificateStore()
        {
            if (!OperatingSystem.IsWindows())
            {
                _outputHelper.WriteLine("Skipped: Windows-only check");
                return;
            }

            using var dataset = Gdal.Open("/vsicurl/https://cdn.proj.org/us_noaa_uthpgn.tif", Access.GA_ReadOnly);

            Assert.NotNull(dataset);
            Assert.Equal(33, dataset.RasterXSize);
            Assert.Equal(29, dataset.RasterYSize);
            Assert.Equal(2, dataset.RasterCount);
        }

        /// <summary>
        /// Regression test for #294. Schannel libcurl failed with CRYPT_E_NO_REVOCATION_CHECK
        /// (0x80092012) when the server chain is trusted but the leaf has no OCSP/AIA or CRL
        /// distribution point (for example behind a TLS-inspection proxy).
        /// Needs an elevated process because the test root CA goes to LocalMachine\Root.
        /// Without elevation the test skips silently (it is reported as passed), except on
        /// GitHub Actions, where it fails.
        /// A second server whose leaf chains to a root that is in no trust store is the negative
        /// control: reading it must fail, which shows that TLS verification is active.
        /// A third read sets CURL_CA_BUNDLE (CURLOPT_CAINFO) to a PEM with the test root, which covers
        /// the libcurl Schannel manual verification path next to the default auto-validation path.
        /// </summary>
        [Fact]
        public void VsiCurl_Https_ChainWithoutRevocationInfo_Succeeds_Windows()
        {
            if (!OperatingSystem.IsWindows())
            {
                _outputHelper.WriteLine("Skipped: Windows-only check (Schannel libcurl)");
                return;
            }

            using var pki = TestPki.Create();

            // CurrentUser\Root is not an option: adding to it shows a confirmation dialog that hangs CI.
            X509Store store = null;
            try
            {
                store = new X509Store(StoreName.Root, StoreLocation.LocalMachine);
                store.Open(OpenFlags.ReadWrite);
                store.Add(pki.RootPublic);
            }
            catch (Exception ex) when (ex is CryptographicException or UnauthorizedAccessException)
            {
                store?.Dispose();
                // CI runners are elevated: a setup failure there must not pass as a skip.
                Assert.True(Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true",
                    "Cannot write to LocalMachine\\Root on CI: " + ex.Message);
                _outputHelper.WriteLine(
                    "Skipped: cannot write to LocalMachine\\Root, run the tests elevated (administrator) to enable this check. "
                    + ex.Message);
                return;
            }

            try
            {
                // Premise checks: the chain is trusted by the OS, and nothing in it carries revocation info.
                // A failure further down points at libcurl/Schannel or GDAL rather than at the test PKI,
                // most likely at revocation handling.
                Assert.DoesNotContain(pki.Leaf.Extensions, IsRevocationInfoExtension);
                Assert.DoesNotContain(pki.RootPublic.Extensions, IsRevocationInfoExtension);
                using (var chain = new X509Chain())
                {
                    chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                    var trusted = chain.Build(pki.Leaf);
                    Assert.True(trusted,
                        "Test setup problem: the generated chain is not trusted after adding the root to LocalMachine\\Root: "
                        + string.Join("; ", chain.ChainStatus.Select(x => x.StatusInformation.Trim())));
                    Assert.Equal(pki.RootPublic.Thumbprint, chain.ChainElements[^1].Certificate.Thumbprint);
                }

                var payload = new byte[40_000];
                new Random(294).NextBytes(payload);

                // Negative control PKI: an independent root that is never added to any store.
                using var untrustedPki = TestPki.Create();
                using var server = TlsPayloadServer.Start(pki.Leaf, payload);
                using var untrustedServer = TlsPayloadServer.Start(untrustedPki.Leaf, payload);

                // No TLS options here on purpose (no UNSAFESSL, no CA bundle): the default Schannel setup is under test.
                // The negative control below fails the test if such an option is set in the environment.
                // CPL_VSIL_CURL_NON_CACHED is not used: GDAL splits it on ':', so it cannot hold a URL prefix with a port.
                // ReadThroughVsiCurl clears the /vsicurl/ cache before every read instead.
                var config = new Dictionary<string, string>
                {
                    ["GDAL_HTTP_MAX_RETRY"] = "0",
                    ["GDAL_HTTP_TIMEOUT"] = "30",
                };
                var previous = config.Keys.ToDictionary(x => x, x => Gdal.GetConfigOption(x, null));
                try
                {
                    foreach (var option in config)
                    {
                        Gdal.SetConfigOption(option.Key, option.Value);
                    }

                    var trustedRead = ReadThroughVsiCurl(server, payload);
                    if (!trustedRead.Matches)
                    {
                        Assert.Fail($"Reading {trustedRead.Url} through GDAL failed {trustedRead.Description}");
                    }

                    // Negative control: the same payload from a server whose root is not trusted must not be readable.
                    // Otherwise verification is off (GDAL_HTTP_UNSAFESSL, a CA bundle or another override)
                    // and the read above did not prove that Schannel accepted a chain without revocation info.
                    var untrustedRead = ReadThroughVsiCurl(untrustedServer, payload);
                    _outputHelper.WriteLine($"Negative control, reading {untrustedRead.Url} through GDAL {untrustedRead.Description}");
                    Assert.False(untrustedRead.Matches,
                        $"Negative control failed: {untrustedRead.Url} has an untrusted root but was read through GDAL, "
                        + $"so TLS verification is not active. {untrustedRead.Description}");
                    Assert.True(untrustedServer.Requests.Count == 0,
                        $"Negative control failed: the untrusted server at {untrustedRead.Url} received an HTTP request, "
                        + $"so the client accepted its certificate. {untrustedRead.Description}");

                    // Second positive read, through curl's Schannel manual verification path (lib/vtls/schannel_verify.c).
                    // That path is used when CURLOPT_CAINFO is set. GDAL maps CURL_CA_BUNDLE to it in cpl_http.cpp.
                    // libcurl then builds the chain itself instead of leaving it to Schannel, and this is the path
                    // that reported "the revocation status is unknown" in #294. The bundle holds only the test root.
                    // It is set after the negative control on purpose, so the control still runs without a CA bundle.
                    var caBundle = Path.Combine(Path.GetTempPath(), $"gdal-294-ca-{Guid.NewGuid():N}.pem");
                    var previousCaBundle = Gdal.GetConfigOption("CURL_CA_BUNDLE", null);
                    try
                    {
                        File.WriteAllText(caBundle, pki.RootPublic.ExportCertificatePem());
                        Gdal.SetConfigOption("CURL_CA_BUNDLE", caBundle);

                        var caInfoRead = ReadThroughVsiCurl(server, payload);
                        Assert.True(caInfoRead.Matches,
                            $"CAINFO/manual verification path: reading {caInfoRead.Url} with CURL_CA_BUNDLE={caBundle} failed {caInfoRead.Description}");
                    }
                    finally
                    {
                        Gdal.SetConfigOption("CURL_CA_BUNDLE", previousCaBundle);
                        File.Delete(caBundle);
                        Gdal.VSICurlClearCache();
                    }
                }
                finally
                {
                    foreach (var option in previous)
                    {
                        Gdal.SetConfigOption(option.Key, option.Value);
                    }

                    Gdal.VSICurlClearCache();
                }
            }
            finally
            {
                try
                {
                    store.Remove(pki.RootPublic);
                }
                catch (Exception ex)
                {
                    // Do not mask the test result. xunit shows this output for failing tests or at detailed
                    // verbosity only, so a leftover trusted test root is easy to miss on a passing run.
                    _outputHelper.WriteLine(
                        $"WARNING: failed to remove the test root {pki.RootPublic.Subject} "
                        + $"(thumbprint {pki.RootPublic.Thumbprint}) from LocalMachine\\Root: {ex.Message}");
                }

                store.Dispose();
            }
        }

        private static bool IsRevocationInfoExtension(X509Extension extension)
        {
            // CRL Distribution Points, Authority Information Access (OCSP / CA issuers), Freshest CRL
            return extension.Oid?.Value is "2.5.29.31" or "1.3.6.1.5.5.7.1.1" or "2.5.29.46";
        }

        /// <summary>
        /// Copies the payload of the server through /vsicurl/ into a temp file and compares it with the expected bytes.
        /// A failed read is reported in the result, not thrown. The GDAL error state is reset afterwards,
        /// so an expected failure does not leak into later tests.
        /// </summary>
        private static VsiReadResult ReadThroughVsiCurl(TlsPayloadServer server, byte[] payload)
        {
            var url = $"/vsicurl/https://localhost:{server.Port}/payload.bin";
            var copy = Path.Combine(Path.GetTempPath(), $"gdal-294-{Guid.NewGuid():N}.bin");
            try
            {
                Gdal.VSICurlClearCache();
                Gdal.ErrorReset();
                Gdal.VSIErrorReset();

                var copyResult = -1;
                string exceptionMessage = null;
                try
                {
                    copyResult = Gdal.CopyFile(url, copy, IntPtr.Zero, -1, null, null, null);
                }
                catch (Exception ex)
                {
                    exceptionMessage = ex.Message;
                }

                var received = copyResult == 0 && File.Exists(copy) ? File.ReadAllBytes(copy) : null;
                var matches = received != null && received.AsSpan().SequenceEqual(payload);

                // The VSI error carries the transport level reason, for example the schannel error text.
                var description =
                    $"(CopyFile returned {copyResult}, "
                    + $"received {(received == null ? "nothing" : received.Length + " bytes")} of {payload.Length}).{Environment.NewLine}"
                    + $"Exception: {exceptionMessage ?? "<none>"}{Environment.NewLine}"
                    + $"GDAL last error: {Gdal.GetLastErrorMsg()}{Environment.NewLine}"
                    + $"VSI last error: {Gdal.VSIGetLastErrorMsg()}{Environment.NewLine}"
                    + $"Server requests: [{string.Join(" | ", server.Requests)}]{Environment.NewLine}"
                    + $"Server errors: [{string.Join(" | ", server.Errors)}]";
                return new VsiReadResult(url, matches, description);
            }
            finally
            {
                File.Delete(copy);
                Gdal.VSICurlClearCache();
                Gdal.ErrorReset();
                Gdal.VSIErrorReset();
            }
        }

        private sealed class VsiReadResult
        {
            public VsiReadResult(string url, bool matches, string description)
            {
                Url = url;
                Matches = matches;
                Description = description;
            }

            public string Url { get; }

            /// <summary>True when the copy succeeded and the bytes equal the payload.</summary>
            public bool Matches { get; }

            /// <summary>The CopyFile outcome, the GDAL and VSI errors and what the server saw.</summary>
            public string Description { get; }
        }

        [Theory]
        [MemberData(nameof(RasterDriversInCurrentVersion), DisableDiscoveryEnumeration = true)]
        public void AllRasterDriversAvailable(string driver)
        {
            var driverByName = Gdal.GetDriverByName(driver);
            _outputHelper.WriteLine(
                driverByName != default ? $"{driver} loaded successfully" : $"Failed to load {driver}");
            Assert.NotNull(driverByName);
        }

        [Theory]
        [MemberData(nameof(VectorDriversInCurrentVersion), DisableDiscoveryEnumeration = true)]
        public void AllVectorDriversAvailable(string driver)
        {
            var driverByName = Ogr.GetDriverByName(driver);
            _outputHelper.WriteLine(
                driverByName != default ? $"{driver} loaded successfully" : $"Failed to load {driver}");
            Assert.NotNull(driverByName);
        }

        [Theory]
        [MemberData(nameof(ValidTestData), DisableDiscoveryEnumeration = true)]
        public void GetProjString(string file)
        {
            using var dataset = Gdal.Open(file, Access.GA_ReadOnly);

            string wkt = dataset.GetProjection();

            using var spatialReference = new OSGeo.OSR.SpatialReference(wkt);

            spatialReference.ExportToProj4(out string projString);

            Assert.False(string.IsNullOrWhiteSpace(projString));
        }


        [Theory]
        [MemberData(nameof(ValidTestData), DisableDiscoveryEnumeration = true)]
        public void GetGdalInfoRaster(string file)
        {
            using var inputDataset = Gdal.Open(file, Access.GA_ReadOnly);

            var info = Gdal.GDALInfo(inputDataset, new GDALInfoOptions(null));

            Assert.NotNull(info);
        }


        [Theory]
        [MemberData(nameof(ValidTestDataVector), DisableDiscoveryEnumeration = true)]
        public void GetGdalInfoVector(string file)
        {
            var f = OSGeo.OGR.Ogr.Open(file, 0);

            Assert.NotNull(f);

            for (var i = 0; i < f.GetLayerCount(); i++)
            {
                Assert.NotNull(f.GetLayerByIndex(i));
            }
        }

        [Fact]
        public void GdalDoesNotFailOnMakeValid()
        {
            var wkt = _staticWkt;
            var geom = Geometry.CreateFromWkt(wkt);
            Assert.False(geom.IsValid());
            var valid = geom.MakeValid(null);
            Assert.True(valid.IsValid());
        }

        [Theory]
        [MemberData(nameof(ValidTestDataVector), DisableDiscoveryEnumeration = true)]
        public void ConvertShapeToParquet(string shapefile)
        {
            using var ds = Gdal.OpenEx(shapefile, 0, null, null, null);
            var targetPath = Extensions.GetTestDataFolder("samples-vector-parquet");
            Directory.CreateDirectory(targetPath);
            var targetPathDs = Path.Combine(targetPath,
                Path.GetFileNameWithoutExtension(shapefile) + "-generated.parquet");
            var options = new GDALVectorTranslateOptions(new[] { "-f", "Parquet", "-nlt", "PROMOTE_TO_MULTI" });
            using var copy = Gdal.wrapper_GDALVectorTranslateDestName(targetPathDs, ds, options, null, null);
            Assert.NotNull(copy);
            Assert.True(File.Exists(targetPathDs));
        }

        [Theory]
        [MemberData(nameof(ValidTestDataVector), DisableDiscoveryEnumeration = true)]
        public void ConvertShapeToArrow(string shapefile)
        { 
            using var ds = Gdal.OpenEx(shapefile, 0, null, null, null);
            var targetPath = Extensions.GetTestDataFolder("samples-vector-arrow");
            Directory.CreateDirectory(targetPath);
            var targetPathDs = Path.Combine(targetPath,
                Path.GetFileNameWithoutExtension(shapefile) + "-generated.arrow");
            var options = new GDALVectorTranslateOptions(new[] { "-f", "Arrow", "-nlt", "PROMOTE_TO_MULTI" });
            using var copy = Gdal.wrapper_GDALVectorTranslateDestName(targetPathDs, ds, options, null, null);
            Assert.NotNull(copy);
            Assert.True(File.Exists(targetPathDs));
        }

        [Theory]
        [MemberData(nameof(ValidTestDataVectorParquet), DisableDiscoveryEnumeration = true)]
        public void GetGdalInfoVectorParquet(string file)
        {
            using var f = Ogr.Open(file, 0);
            Assert.NotNull(f);
            for (var i = 0; i < f.GetLayerCount(); i++)
            {
                Assert.NotNull(f.GetLayerByIndex(i));
            }
        }

        [Theory]
        [MemberData(nameof(ValidTestDataVectorArrow), DisableDiscoveryEnumeration = true)]
        public void GetGdalInfoVectorArrow(string file)
        {
            using var f = Ogr.Open(file, 0);
            Assert.NotNull(f);
            for (var i = 0; i < f.GetLayerCount(); i++)
            {
                Assert.NotNull(f.GetLayerByIndex(i));
            }
        }

        private static string _staticWkt =
                "POLYGON((8.39475541866082 18.208975124406155,24.390849168660818 39.41962323304138,43.19944291866082 27.430752179449893,3.9123335436608198 22.736137385695233,8.39475541866082 18.208975124406155))";

        public static IEnumerable<object[]> ValidTestData
        {
            get
            {
                var names = Directory.EnumerateFiles(Extensions.GetTestDataFolder("samples-raster"), "*_valid.tif");
                return names.Select(x => new[] { x });
            }
        }

        internal static string GetEnvRID()
        {
            var isArm = RuntimeInformation.ProcessArchitecture is Architecture.Arm64;
            if (File.Exists(@"/System/Library/CoreServices/SystemVersion.plist"))
            {
                return isArm ? "osx-arm64" : "osx-x64";
            }

            return Environment.OSVersion.Platform switch
            {
                PlatformID.Unix => isArm ? "unix-arm64" : "unix-x64",
                PlatformID.Win32NT => "win",
                _ => throw new PlatformNotSupportedException(),
            };
        }

        public static IEnumerable<object[]> RasterDriversInCurrentVersion
        {
            get => GetDriverNamesFromFormatFile("raster");
        }

        public static IEnumerable<object[]> VectorDriversInCurrentVersion
        {
            get => GetDriverNamesFromFormatFile("vector");
        }

        private static IEnumerable<object[]> GetDriverNamesFromFormatFile(string type)
        {
            var folder = Extensions.GetTestDataFolder("../gdal-formats");
            var rid = GetEnvRID();
            var ridTrimmed = rid.Contains('-') ? rid.Substring(0, rid.IndexOf('-')) : rid;

            var ciFolder = Path.Combine(folder, $"formats-{rid}");
            // check if the folder exists in CI environment
            if (!Directory.Exists(ciFolder))
            {
                ciFolder = folder; // fallback to the default path
            }

            var file = Path.Combine(ciFolder, $"gdal-formats-{ridTrimmed}-{type}.txt");
            if (!File.Exists(file))
            {
                throw new FileNotFoundException($"File not found: {file}");
            }

            var formats = File.ReadAllLines(file)
                .Where(x => x.Contains(type))
                .Select(x => x[..x.IndexOf('-')].Trim())
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Distinct()
                .Select(x => new[] { x });

            return formats;
        }

        public static IEnumerable<object[]> ValidTestDataVector
        {
            get
            {
                var names = Directory.EnumerateFiles(Extensions.GetTestDataFolder("samples-vector"), "*.shp");
                return names.Select(x => new[] { x });
            }
        }

        public static IEnumerable<object[]> ValidTestDataVectorParquet
        {
            get
            {
                var names = Directory.EnumerateFiles(Extensions.GetTestDataFolder("samples-vector-parquet"), "*.parquet");
                return names.Select(x => new[] { x });
            }
        }

        public static IEnumerable<object[]> ValidTestDataVectorArrow
        {
            get
            {
                var names = Directory.EnumerateFiles(Extensions.GetTestDataFolder("samples-vector-arrow"), "*.arrow");
                return names.Select(x => new[] { x });
            }
        }

        /// <summary>
        /// Throwaway PKI for the #294 test: a self-signed test root and a localhost leaf signed by it.
        /// Every call creates an independent root, so a second instance serves as an untrusted chain.
        /// Neither certificate has CRL Distribution Points or Authority Information Access.
        /// </summary>
        private sealed class TestPki : IDisposable
        {
            private const string PfxPassword = "gdal-294";

            /// <summary>Root certificate without the private key, safe to put into a trust store.</summary>
            public X509Certificate2 RootPublic { get; private set; }

            /// <summary>Leaf with a persisted private key (Schannel server auth rejects ephemeral keys).</summary>
            public X509Certificate2 Leaf { get; private set; }

            public static TestPki Create()
            {
                // The leaf validity must be nested in the root validity, both are backdated for clock skew.
                var now = DateTimeOffset.UtcNow;
                var rootNotBefore = now.AddMinutes(-10);
                var rootNotAfter = now.AddDays(2);
                var leafNotBefore = now.AddMinutes(-5);
                var leafNotAfter = now.AddDays(1);

                using var rootKey = RSA.Create(2048);
                var rootRequest = new CertificateRequest(
                    $"CN=MaxRev.Gdal test root {Guid.NewGuid():N}", rootKey, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                rootRequest.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true));
                rootRequest.CertificateExtensions.Add(new X509KeyUsageExtension(
                    X509KeyUsageFlags.KeyCertSign | X509KeyUsageFlags.CrlSign, true));
                rootRequest.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(rootRequest.PublicKey, false));
                using var root = rootRequest.CreateSelfSigned(rootNotBefore, rootNotAfter);

                using var leafKey = RSA.Create(2048);
                var leafRequest = new CertificateRequest(
                    "CN=localhost", leafKey, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                leafRequest.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, false));
                leafRequest.CertificateExtensions.Add(new X509KeyUsageExtension(
                    X509KeyUsageFlags.DigitalSignature | X509KeyUsageFlags.KeyEncipherment, true));
                leafRequest.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(
                    new OidCollection { new Oid("1.3.6.1.5.5.7.3.1", "Server Authentication") }, false));
                var san = new SubjectAlternativeNameBuilder();
                san.AddDnsName("localhost");
                san.AddIpAddress(IPAddress.Loopback);
                leafRequest.CertificateExtensions.Add(san.Build());
                leafRequest.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(leafRequest.PublicKey, false));
                leafRequest.CertificateExtensions.Add(
                    X509AuthorityKeyIdentifierExtension.CreateFromCertificate(root, true, false));

                var serial = RandomNumberGenerator.GetBytes(8);
                serial[0] = (byte)((serial[0] & 0x7F) | 0x10);
                using var leafPublic = leafRequest.Create(root, leafNotBefore, leafNotAfter, serial);
                using var leafWithKey = leafPublic.CopyWithPrivateKey(leafKey);

                // Round-trip through PFX so the private key is persisted, Schannel server auth fails with ephemeral keys.
                var pfx = leafWithKey.Export(X509ContentType.Pfx, PfxPassword);
                return new TestPki
                {
                    RootPublic = X509CertificateLoader.LoadCertificate(root.RawData),
                    Leaf = X509CertificateLoader.LoadPkcs12(pfx, PfxPassword),
                };
            }

            public void Dispose()
            {
                RootPublic?.Dispose();
                Leaf?.Dispose();
            }
        }

        /// <summary>
        /// Minimal HTTPS/1.1 server on 127.0.0.1 serving one fixed payload at /payload.bin.
        /// Handles HEAD, GET and GET with a Range header, one request per connection (Connection: close).
        /// Per connection failures are recorded instead of thrown, because a client that rejects the
        /// certificate aborts the handshake.
        /// </summary>
        private sealed class TlsPayloadServer : IDisposable
        {
            private const string PayloadPath = "/payload.bin";
            private static readonly TimeSpan ConnectionTimeout = TimeSpan.FromSeconds(30);

            private readonly TcpListener _listener;
            private readonly X509Certificate2 _certificate;
            private readonly byte[] _payload;
            private readonly CancellationTokenSource _cts = new CancellationTokenSource();
            private readonly ConcurrentBag<Task> _connections = new ConcurrentBag<Task>();
            private readonly ConcurrentQueue<string> _requests = new ConcurrentQueue<string>();
            private readonly ConcurrentQueue<string> _errors = new ConcurrentQueue<string>();
            private Task _acceptLoop;

            private TlsPayloadServer(X509Certificate2 certificate, byte[] payload)
            {
                _certificate = certificate;
                _payload = payload;
                _listener = new TcpListener(IPAddress.Loopback, 0);
            }

            public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

            public IReadOnlyCollection<string> Requests => _requests.ToArray();

            public IReadOnlyCollection<string> Errors => _errors.ToArray();

            public static TlsPayloadServer Start(X509Certificate2 certificate, byte[] payload)
            {
                var server = new TlsPayloadServer(certificate, payload);
                server._listener.Start();
                server._acceptLoop = Task.Run(server.AcceptLoopAsync);
                return server;
            }

            public void Dispose()
            {
                _cts.Cancel();
                _listener.Stop();
                try
                {
                    Task.WhenAll(_connections.Append(_acceptLoop).ToArray()).Wait(TimeSpan.FromSeconds(5));
                }
                catch (AggregateException)
                {
                    // connection handlers and the accept loop record or swallow their own failures, nothing to report during teardown
                }

                _cts.Dispose();
            }

            private async Task AcceptLoopAsync()
            {
                while (!_cts.IsCancellationRequested)
                {
                    TcpClient client;
                    try
                    {
                        client = await _listener.AcceptTcpClientAsync(_cts.Token);
                    }
                    catch (Exception ex) when (ex is OperationCanceledException or ObjectDisposedException)
                    {
                        return;
                    }
                    catch (SocketException ex)
                    {
                        _errors.Enqueue($"accept: {ex.Message}");
                        continue;
                    }

                    _connections.Add(Task.Run(() => HandleConnectionAsync(client)));
                }
            }

            private async Task HandleConnectionAsync(TcpClient client)
            {
                try
                {
                    using (client)
                    {
                        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(_cts.Token);
                        timeout.CancelAfter(ConnectionTimeout);
                        var token = timeout.Token;

                        await using var ssl = new SslStream(client.GetStream(), false);
                        await ssl.AuthenticateAsServerAsync(new SslServerAuthenticationOptions
                        {
                            ServerCertificate = _certificate,
                            ClientCertificateRequired = false,
                            EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13,
                        }, token);

                        var request = await ReadRequestHeadAsync(ssl, token);
                        if (request == null)
                        {
                            return; // client closed the connection before sending a complete request head
                        }

                        _requests.Enqueue(request.Replace("\r\n", " ").Trim());
                        await WriteResponseAsync(ssl, request, token);
                        await ssl.ShutdownAsync();
                    }
                }
                catch (Exception ex)
                {
                    _errors.Enqueue($"{ex.GetType().Name}: {ex.Message}");
                }
            }

            private static async Task<string> ReadRequestHeadAsync(Stream stream, CancellationToken token)
            {
                var buffer = new byte[16 * 1024];
                var total = 0;
                while (true)
                {
                    if (total == buffer.Length)
                    {
                        throw new InvalidDataException("HTTP request header is too large");
                    }

                    var read = await stream.ReadAsync(buffer.AsMemory(total), token);
                    if (read == 0)
                    {
                        return null;
                    }

                    total += read;
                    var head = Encoding.ASCII.GetString(buffer, 0, total);
                    if (head.Contains("\r\n\r\n", StringComparison.Ordinal))
                    {
                        return head;
                    }
                }
            }

            private async Task WriteResponseAsync(Stream stream, string requestHead, CancellationToken token)
            {
                var lines = requestHead.Split("\r\n");
                var requestLine = lines[0].Split(' ');
                var method = requestLine[0];
                var path = requestLine.Length > 1 ? requestLine[1].Split('?')[0] : string.Empty;
                var range = lines.Skip(1)
                    .Select(x => x.Split(':', 2))
                    .Where(x => x.Length == 2 && x[0].Trim().Equals("Range", StringComparison.OrdinalIgnoreCase))
                    .Select(x => x[1].Trim())
                    .FirstOrDefault();

                if (path != PayloadPath)
                {
                    await WriteAsync(stream, "404 Not Found", null, Encoding.ASCII.GetBytes("not found"), true, token);
                    return;
                }

                if (method != "GET" && method != "HEAD")
                {
                    await WriteAsync(stream, "405 Method Not Allowed", "Allow: GET, HEAD\r\n", Array.Empty<byte>(), true, token);
                    return;
                }

                var length = _payload.Length;
                var sendBody = method == "GET";
                if (sendBody && range != null && TryParseRange(range, length, out var start, out var end))
                {
                    if (start >= length)
                    {
                        await WriteAsync(stream, "416 Range Not Satisfiable", $"Content-Range: bytes */{length}\r\n",
                            Array.Empty<byte>(), true, token);
                        return;
                    }

                    var slice = new ReadOnlyMemory<byte>(_payload, (int)start, (int)(end - start + 1));
                    await WriteAsync(stream, "206 Partial Content", $"Content-Range: bytes {start}-{end}/{length}\r\n",
                        slice, true, token);
                    return;
                }

                // HEAD gets the headers of the full response and no body.
                await WriteAsync(stream, "200 OK", null, _payload, sendBody, token, length);
            }

            private static async Task WriteAsync(Stream stream, string status, string extraHeaders,
                ReadOnlyMemory<byte> body, bool sendBody, CancellationToken token, int? contentLength = null)
            {
                var head = $"HTTP/1.1 {status}\r\n"
                           + "Content-Type: application/octet-stream\r\n"
                           + "Accept-Ranges: bytes\r\n"
                           + "Connection: close\r\n"
                           + extraHeaders
                           + $"Content-Length: {contentLength ?? body.Length}\r\n\r\n";
                await stream.WriteAsync(Encoding.ASCII.GetBytes(head), token);
                if (sendBody)
                {
                    await stream.WriteAsync(body, token);
                }

                await stream.FlushAsync(token);
            }

            /// <summary>
        /// Parses the first range of "bytes=a-b", "bytes=a-" or "bytes=-n". The end is clamped to length - 1.
        /// Returns true for an unsatisfiable range (start at or beyond the length), which the caller answers with 416,
        /// and false for a malformed one, which the caller answers with the full payload (200).
        /// </summary>
            private static bool TryParseRange(string header, int length, out long start, out long end)
            {
                start = 0;
                end = 0;
                if (!header.StartsWith("bytes=", StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }

                var spec = header.Substring("bytes=".Length).Split(',')[0].Trim();
                var dash = spec.IndexOf('-');
                if (dash < 0)
                {
                    return false;
                }

                var first = spec.Substring(0, dash);
                var last = spec.Substring(dash + 1);
                if (first.Length == 0)
                {
                    if (!long.TryParse(last, NumberStyles.None, CultureInfo.InvariantCulture, out var suffix) || suffix <= 0)
                    {
                        return false;
                    }

                    start = Math.Max(0, length - suffix);
                    end = length - 1;
                    return true;
                }

                if (!long.TryParse(first, NumberStyles.None, CultureInfo.InvariantCulture, out start))
                {
                    return false;
                }

                if (last.Length == 0)
                {
                    end = length - 1;
                }
                else if (long.TryParse(last, NumberStyles.None, CultureInfo.InvariantCulture, out var requestedEnd))
                {
                    end = Math.Min(requestedEnd, length - 1);
                }
                else
                {
                    return false;
                }

                return start < length ? end >= start : true;
            }
        }
    }
}
