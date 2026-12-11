import mrs.shaded.provider.com.cloud.apigateway.sdk.utils.Client;
import mrs.shaded.provider.com.cloud.apigateway.sdk.utils.Request;
import org.apache.http.Header;
import org.apache.http.client.methods.HttpRequestBase;

import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.HashMap;
import java.util.Map;
import java.util.Scanner;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Read-only IAM preflight for MRS "Guardian + Ranger OBS path auth".
 *
 * Guardian gets OBS credentials like this: the cloud-service agency bound to the cluster (ECS agency)
 * assumes the account agency named by token.server.access.label.agency.name. This program repeats
 * exactly that first hop, with the same SDK Guardian uses (com.cloud.sdk Signer inside
 * mrs-obs-provider), so it proves which agency name is right BEFORE any cluster configuration changes.
 *
 * It only creates a short-lived IAM token. It changes nothing, and prints status codes and error
 * messages only: never the credentials or the token.
 *
 * Environment:
 *   IAM_AGENCY_ECS   cloud-service agency bound to the cluster (see node metadata "agency_name")
 *   IAM_CANDIDATES   comma separated account agency names to try, e.g. "<ACCOUNT_AGENCY>,other-name"
 *   IAM_REGION       defaults to cn-north-4
 *
 * Exit code 0 when at least one candidate could be assumed, 1 when none could, 2 on bad usage.
 */
public class IamAssumeCheck {
    private static final String META = "http://169.254.169.254/openstack/latest";

    private static String find(String s, String key) {
        Matcher m = Pattern.compile("\"" + key + "\"\\\\?\\s*:\\s*\\\\?\"([^\"\\\\]+)").matcher(s);
        return m.find() ? m.group(1) : null;
    }

    private static String http(String method, String url, Map<String, String> headers, String body) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setRequestMethod(method);
        c.setConnectTimeout(15000);
        c.setReadTimeout(20000);
        if (headers != null) {
            for (Map.Entry<String, String> e : headers.entrySet()) {
                c.setRequestProperty(e.getKey(), e.getValue());
            }
        }
        if (body != null) {
            c.setDoOutput(true);
            byte[] b = body.getBytes("UTF-8");
            c.setFixedLengthStreamingMode(b.length);
            try (OutputStream os = c.getOutputStream()) {
                os.write(b);
            }
        }
        int code = c.getResponseCode();
        InputStream in = code >= 400 ? c.getErrorStream() : c.getInputStream();
        String rb = in == null ? "" : new Scanner(in, "UTF-8").useDelimiter("\\A").next();
        return code + "\n" + rb + "\n" + (c.getHeaderField("X-Subject-Token") != null ? "yes" : "no");
    }

    private static String group(String text, String regex) {
        Matcher m = Pattern.compile(regex).matcher(text);
        return m.find() ? m.group(1) : "";
    }

    public static void main(String[] args) throws Exception {
        String ecsAgency = System.getenv("IAM_AGENCY_ECS") == null ? "" : System.getenv("IAM_AGENCY_ECS").trim();
        String region = System.getenv("IAM_REGION") == null ? "cn-north-4" : System.getenv("IAM_REGION").trim();
        String cand = System.getenv("IAM_CANDIDATES") == null ? "" : System.getenv("IAM_CANDIDATES").trim();
        if (ecsAgency.isEmpty() || cand.isEmpty()) {
            System.err.println("Set IAM_AGENCY_ECS (cluster agency) and IAM_CANDIDATES (comma separated account agency names).");
            System.exit(2);
        }

        Map<String, String> role = new HashMap<String, String>();
        role.put("X-aws-iam-role", ecsAgency);
        http("PUT", META + "/meta_data.json", role, null);
        String[] sec = http("POST", META + "/securitykey", role, null).split("\n", 2);
        String[] metaParts = http("GET", META + "/meta_data.json", null, null).split("\n", 2);
        String creds = sec[1], meta = metaParts[1];
        String ak = find(creds, "access"), sk = find(creds, "secret"), tok = find(creds, "securitytoken");
        String domainId = find(meta, "user_domain_id"), projectId = find(meta, "project_id");
        if (ak == null || sk == null || tok == null) {
            System.out.println("Could not obtain temporary credentials for agency " + ecsAgency + " (HTTP " + sec[0] + ").");
            System.exit(1);
        }
        System.out.println("cluster agency " + ecsAgency + ": temporary credentials OK | domain=" + domainId + " | project=" + projectId);

        String host = "iam." + region + ".myhuaweicloud.com";
        String url = "https://" + host + "/v3/auth/tokens";
        boolean ok = false;
        for (String raw : cand.split("\\s*,\\s*")) {
            String name = raw.trim();
            if (name.isEmpty()) {
                continue;
            }
            // Same request Guardian builds: assume_role with "agency_name", scoped to the project.
            String body = "{\"auth\":{\"identity\":{\"methods\":[\"assume_role\"],\"assume_role\":{\"domain_id\":\"" + domainId
                    + "\",\"agency_name\":\"" + name + "\"}},\"scope\":{\"project\":{\"id\":\"" + projectId + "\"}}}}";
            Request r = new Request();
            r.setKey(ak);
            r.setSecret(sk);
            r.setMethod("POST");
            r.setUrl(url);
            r.addHeader("Content-Type", "application/json;charset=utf8");
            r.addHeader("X-Security-Token", tok);
            r.addHeader("X-Domain-Id", domainId);
            r.setBody(body);
            HttpRequestBase req = Client.sign(r);
            Map<String, String> headers = new HashMap<String, String>();
            for (Header h : req.getAllHeaders()) {
                String hn = h.getName();
                if (hn.equalsIgnoreCase("Host") || hn.equalsIgnoreCase("Content-Length") || hn.equalsIgnoreCase("Transfer-Encoding")) {
                    continue;
                }
                headers.put(hn, h.getValue());
            }
            String[] resp = http("POST", url, headers, body).split("\n");
            String code = resp[0];
            String rb = resp.length > 1 ? resp[1] : "";
            String hasToken = resp.length > 2 ? resp[2] : "no";
            boolean success = code.equals("201") || code.equals("200");
            System.out.println(String.format("  assume %-32s HTTP %s token=%s %s %s", name, code, hasToken,
                    group(rb, "error_code\"?\\s*:\\s*\"?([^\"\\\\]+)"), group(rb, "error_msg\"?\\s*:\\s*\"?([^\"\\\\]{0,200})")));
            if (success) {
                System.out.println("ACCOUNT_AGENCY=" + name);
                ok = true;
                break;
            }
        }
        System.exit(ok ? 0 : 1);
    }
}
