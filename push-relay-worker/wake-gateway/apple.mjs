import { createPrivateKey, randomUUID, sign } from "node:crypto";
import { connect } from "node:http2";

function signer(team, id, pem) {
  if (!team || !id || !pem) throw new Error("Apple operator credentials required");
  const key = createPrivateKey(pem);
  if (key.asymmetricKeyDetails?.namedCurve !== "prime256v1") throw new Error("expected P-256 key");
  const b64 = value => Buffer.from(JSON.stringify(value)).toString("base64url");
  let issued = 0, cached = "";
  return () => {
    const now = Math.floor(Date.now()/1000);
    if (!cached || now-issued > 2400) {
      const data = b64({alg:"ES256",kid:id,typ:"JWT"}) + "." + b64({iss:team,iat:now});
      const sig = sign("sha256", Buffer.from(data), {key, dsaEncoding:"ieee-p1363"});
      cached = data + "." + sig.toString("base64url");
      issued = now;
    }
    return cached;
  };
}

export function appleProvider(config, {open = connect, post = fetch} = {}) {
  const {environment, team, apnsKeyID, apnsKey, checkKeyID, checkKey} = config;
  if (!["sandbox","production"].includes(environment)) throw new Error("invalid Apple environment");
  const apns = signer(team,apnsKeyID,apnsKey);
  const dc = signer(team,checkKeyID,checkKey);
  const sandbox = environment === "sandbox";
  const checkHost = sandbox ? "https://api.development.devicecheck.apple.com" : "https://api.devicecheck.apple.com";
  const pushHost = sandbox ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com";
  let channel;
  return {
    async verify(proof) {
      const response = await post(checkHost + "/v1/validate_device_token", {
        method:"POST", redirect:"error", signal:AbortSignal.timeout(5500),
        headers:{"authorization":"Bearer " + dc(), "content-type":"application/json"},
        body:JSON.stringify({device_token:proof, transaction_id:randomUUID(), timestamp:Date.now()})
      });
      await response.body?.cancel();
      return response.status === 200;
    },
    send(token, push) {
      return new Promise((resolve,reject)=>{
        if (!channel || channel.destroyed || channel.closed) {
          const session = open(pushHost);
          session.on("error",()=>session.destroy());
          session.on("goaway",()=>session.close());
          channel = session;
        }
        const stream = channel.request({
          ":method":"POST", ":path":"/3/device/"+token, authorization:"bearer "+apns(),
          "content-type":"application/json", "apns-topic":push.topic, "apns-push-type":push.pushType,
          "apns-priority":push.priority, "apns-expiration":String(push.expiration), "apns-collapse-id":push.collapseID
        });
        const unavailable = () => reject(new Error("provider unavailable"));
        stream.on("error",unavailable);
        stream.on("close",unavailable);
        stream.on("response",headers=>resolve(Number(headers[":status"])));
        stream.setTimeout(3500,()=>{unavailable(); stream.close();});
        stream.resume();
        stream.end(JSON.stringify(push.payload));
      });
    },
    close() { channel?.destroy(); }
  };
}
