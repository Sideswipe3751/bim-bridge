using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using BimBridge.Host;

public static class ConduitOpenEndsTests
{
    private const string Target = "\"target\":{\"document\":{\"id\":\"doc-1\",\"title\":\"Test\"}}";

    public static async Task RunHttp()
    {
        var directory = Path.Combine(Path.GetTempPath(), "bim-bridge-host-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            var executor = new FakeExecutor();
            executor.Capabilities.Add("conduit.open_ends");
            using var server = new ConnectorServer(executor, new ConnectorOptions
            {
                Port = GetFreePort(),
                PortFallbackCount = 2,
                InstanceDirectory = directory
            });
            server.Start();
            var descriptorPath = Directory.GetFiles(directory, "*.json").Single();
            using var descriptor = JsonDocument.Parse(File.ReadAllText(descriptorPath));
            using var client = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{server.Port}") };
            client.DefaultRequestHeaders.Authorization =
                new AuthenticationHeaderValue("Bearer", descriptor.RootElement.GetProperty("token").GetString()!);

            var accepted = await Post(client, "read",
                "{\"viewId\":3270784,\"labelContains\":\"Slice\",\"minX\":150,\"minY\":120.5,\"maxX\":190,\"maxY\":180,\"limit\":50}");
            Assert(accepted == HttpStatusCode.Accepted, "valid open-ends query was rejected: " + accepted);
            Assert(executor.LastOperation == "conduit.open_ends", "open-ends operation was not preserved");
            var sent = executor.LastConduit ?? throw new Exception("conduit options were not forwarded");
            Assert(sent.ViewId == 3270784 && sent.LabelContains == "Slice" && sent.Limit == 50, "query options were not preserved");
            Assert(sent.MinX == 150 && sent.MinY == 120.5 && sent.MaxX == 190 && sent.MaxY == 180, "region was not preserved");
            Assert(await Post(client, "read", "{}") == HttpStatusCode.Accepted, "an unfiltered open-ends query was rejected");

            foreach (var invalid in new[]
            {
                "{\"minX\":150,\"minY\":120}",                                   // incomplete region
                "{\"minX\":190,\"minY\":120,\"maxX\":150,\"maxY\":180}",         // min >= max
                "{\"minX\":1e9,\"minY\":120,\"maxX\":1e10,\"maxY\":180}",         // non-physical coordinates
                "{\"firstId\":42,\"secondId\":43}",                              // a conduit pair is not a query
                "{\"limit\":0}", "{\"limit\":501}", "{\"viewId\":0}",
                "{\"labelContains\":\" \"}", "{\"labelContains\":\"" + new string('a', 101) + "\"}"
            })
            {
                Assert(await Post(client, "read", invalid) == HttpStatusCode.BadRequest, "invalid open-ends query was accepted: " + invalid);
            }
            Assert(await Post(client, "write", "{}") == HttpStatusCode.BadRequest, "open-ends query accepted write mode");
            Assert(await Post(client, "read", "{}", includeTarget: false) == HttpStatusCode.BadRequest,
                "open-ends query accepted a request without an exact document");

            executor.Capabilities.Remove("conduit.open_ends");
            Assert(await Post(client, "read", "{}") == HttpStatusCode.Conflict, "open-ends query ran on a connector without the capability");
        }
        finally
        {
            if (Directory.Exists(directory)) Directory.Delete(directory, true);
        }
    }

    private static async Task<HttpStatusCode> Post(HttpClient client, string mode, string conduit, bool includeTarget = true)
    {
        var body = "{\"mode\":\"" + mode + "\",\"operation\":\"conduit.open_ends\",\"conduit\":" + conduit +
                   ",\"timeoutSeconds\":5" + (includeTarget ? "," + Target : "") + "}";
        using var response = await client.PostAsync("/v1/execute", new StringContent(body, Encoding.UTF8, "application/json"));
        return response.StatusCode;
    }

    private static int GetFreePort()
    {
        var listener = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        listener.Stop();
        return port;
    }

    private static void Assert(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }
}
