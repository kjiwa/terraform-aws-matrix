# Reads the homeserver's active accounts as [{name, admin}] and prints one
# "action user" line for each difference from the identity provider:
# deactivate an account whose person is gone, grant or revoke admin to match the
# admin group, and join an account to the default room when $join is true.
# $people and $admins are Cognito handles, $service the service account's
# localpart, which is never touched.
($server | ascii_downcase) as $domain
| ($people | map(ascii_downcase)) as $kept
| ($admins | map(ascii_downcase)) as $chosen
| .[]
| select(.name != "@\($service):\($domain)")
| (.name | ltrimstr("@") | split(":")[0]) as $handle
| if ($kept | index($handle)) == null then
    "deactivate \(.name)"
  else
    (if ($chosen | index($handle)) != null and (.admin | not) then "grant \(.name)"
     elif ($chosen | index($handle)) == null and .admin then "revoke \(.name)"
     else empty end),
    (if $join then "join \(.name)" else empty end)
  end
