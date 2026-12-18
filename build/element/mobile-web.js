// Element sends every iOS and Android browser to its mobile guide unless this
// flag is set, and reads it before anything else; brand.mjs links this script
// ahead of Element's bundle so phones use the web client.
sessionStorage.setItem("skip_mobile_redirect", "true");
