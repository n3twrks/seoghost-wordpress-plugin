#!/usr/bin/env bash
# Plan de test 1.0.5 (garde anti-écrasement) sur le WordPress local Playground. Jamais sur un site client.
# Prérequis : dev/start-playground.sh tourne (http://127.0.0.1:9400).
set -euo pipefail

BASE="${BASE:-http://127.0.0.1:9400}"
DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PW="$(cat "$DIR/playground/out/app-password.txt")"
ID="11111111-2222-4333-8444-$(date +%s | tail -c 13 | xargs printf '%012d')"
SLUG="guide-test-$(date +%s)"   # unique par exécution (la base de test garde les essais précédents)
YOAST="wordpress-seo/wp-seo.php"
PASS=0; FAIL=0

# Le cookie évite la redirection de connexion automatique de Playground.
NOLOGIN="playground_auto_login_already_happened=1"
sg()   { curl -s -b "$NOLOGIN" -H "X-SEOGhost-Key: devkey" -H "Content-Type: application/json" "$@"; }
adm()  { curl -s -b "$NOLOGIN" -u "admin:$APP_PW" -H "Content-Type: application/json" "$@"; }
now()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
ago()  { date -u -v-"$1" +%Y-%m-%dT%H:%M:%SZ; }
step() { printf '\n=== %s ===\n' "$1"; }
show() { echo "$1" | jq .; }
check() { # check <label> <json> <jq expression that must be true>
  if echo "$2" | jq -e "$3" >/dev/null; then echo "  OK   $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi
}
payload() { # payload <title> [extra jq object]
  local extra="${2:-}"; [ -n "$extra" ] || extra='{}'
  jq -n --arg id "$ID" --arg t "$1" --arg slug "$SLUG" --argjson extra "$extra" '{
    seoghost_id: $id, title: $t, slug: $slug, status: "published",
    excerpt: "Extrait SEOGhost", seo_title: ($t + " | SEO"), meta_description: "Meta SEOGhost",
    published_at: "2026-12-01T09:00:00Z", author_name: "admin",
    content_html: "<p>Contenu SEOGhost.</p><p><img src=\"https://picsum.photos/id/10/600/300.jpg\" alt=\"inline\"></p>",
    cover_image_url: "https://picsum.photos/id/20/1200/630.jpg", cover_alt: "cover", tags: ["seo"]
  } + $extra'
}
publish() { sg -X POST "$BASE/wp-json/seoghost/v1/publish" -d "$1"; }
dump()    { adm "$BASE/wp-json/seoghost-dev/v1/dump?post_id=$1"; }

step "0. GET /status"
R=$(sg "$BASE/wp-json/seoghost/v1/status"); show "$(echo "$R" | jq 'del(.categories)')"
check "version 1.0.5 + features" "$R" '.version=="1.0.5" and .features==["conflict_guard","read_post"]'

step "1. Premier envoi"
R=$(publish "$(payload "Guide v1")"); show "$R"
PID=$(echo "$R" | jq -r .post_id); SYNC=$(now)
D=$(dump "$PID"); show "$D"
check "créé, modified_gmt ISO Z, changed_since_sync=false" "$R" '.ok and (.conflict|not) and (.modified_gmt|test("Z$")) and .changed_since_sync==false'
check "catégorie par défaut + hash enregistré + couverture" "$D" '.categories==["Blog SEOGhost"] and (.synced_hash|length)==64 and .thumbnail>0'
DATE1=$(echo "$D" | jq -r .date_gmt)

step "2. Renvoi sans retouche (écrit ; date inchangée malgré un autre published_at)"
sleep 2
# Construit à part : le bash 3.2 de macOS découpe un {…,…} imbriqué dans $(…).
EXTRA=$(jq -nc --arg s "$SYNC" '{if_unmodified_since: $s, published_at: "2026-12-05T09:00:00Z"}')
R=$(publish "$(payload "Guide v2" "$EXTRA")"); show "$R"; SYNC=$(now)
D=$(dump "$PID")
check "écrit" "$R" '.ok and (.conflict|not)'
check "titre v2, date inchangée" "$D" ".title==\"Guide v2\" and .date_gmt==\"$DATE1\""

step "3. Retouche dans l'éditeur puis renvoi (conflit modified, rien d'écrit)"
adm -X POST "$BASE/wp-json/seoghost-dev/v1/edit" -d "{\"post_id\":$PID,\"post_title\":\"Titre retouché par le client\"}" >/dev/null
BEFORE=$(dump "$PID")
R=$(publish "$(payload "Guide v3" "{\"if_unmodified_since\":\"$SYNC\"}")"); show "$R"
AFTER=$(dump "$PID")
check "conflict + reason modified + modified_by" "$R" '.ok and .conflict and .reason=="modified" and .modified_by=="admin" and .changed_since_sync==true'
check "rien d'écrit (état identique)" "$(jq -n --argjson a "$BEFORE" --argjson b "$AFTER" '{same: ($a==$b)}')" '.same'

step "3b. GET /post sur l'article retouché"
R=$(sg "$BASE/wp-json/seoghost/v1/post?seoghost_id=$ID"); show "$(echo "$R" | jq '.content_raw |= .[0:120]')"
check "changed_since_sync=true, titre du client" "$R" '.changed_since_sync==true and .title=="Titre retouché par le client"'

step "4. Renvoi avec force (écrit)"
R=$(publish "$(payload "Guide v4" '{"force":true}')"); show "$R"; SYNC=$(now)
check "écrit" "$R" '.ok and (.conflict|not) and .changed_since_sync==false'
check "titre v4" "$(dump "$PID")" '.title=="Guide v4"'

step "5. Changement de catégorie puis renvoi (pas de conflit, catégorie gardée)"
CAT=$(adm "$BASE/wp-json/wp/v2/categories?search=Choix" | jq '.[0].id')
adm -X POST "$BASE/wp-json/wp/v2/posts/$PID" -d "{\"categories\":[$CAT]}" >/dev/null
R=$(publish "$(payload "Guide v5" "{\"if_unmodified_since\":\"$SYNC\"}")"); show "$R"; SYNC=$(now)
check "écrit" "$R" '.ok and (.conflict|not)'
check "catégorie du client gardée" "$(dump "$PID")" '.categories==["Choix du client"] and .title=="Guide v5"'

step "6. Activation de Yoast (plugin SEO installé après coup) puis renvoi (pas de faux conflit)"
adm -X POST "$BASE/wp-json/seoghost-dev/v1/plugin" -d "{\"plugin\":\"$YOAST\",\"active\":true}" >/dev/null
R=$(sg "$BASE/wp-json/seoghost/v1/post?seoghost_id=$ID")
check "GET /post : pas changé" "$R" '.changed_since_sync==false'
R=$(publish "$(payload "Guide v6" "{\"if_unmodified_since\":\"$SYNC\"}")"); show "$R"; SYNC=$(now)
check "écrit, seo_plugin yoast" "$R" '.ok and (.conflict|not) and .seo_plugin=="yoast"'

step "7. Retouche du title SEO dans Yoast seule (post_modified ne bouge pas) puis renvoi (conflit)"
MOD_BEFORE=$(dump "$PID" | jq -r .modified_gmt)
adm -X POST "$BASE/wp-json/seoghost-dev/v1/yoast-title" -d "{\"post_id\":$PID,\"title\":\"Title Yoast du client\"}" >/dev/null
check "post_modified inchangé" "$(dump "$PID")" ".modified_gmt==\"$MOD_BEFORE\""
R=$(publish "$(payload "Guide v7" "{\"if_unmodified_since\":\"$SYNC\"}")"); show "$R"
check "conflict modified" "$R" '.conflict and .reason=="modified"'

step "8. GET /post avec Yoast"
R=$(sg "$BASE/wp-json/seoghost/v1/post?seoghost_id=$ID"); show "$(echo "$R" | jq '.content_raw |= .[0:120]')"
check "seo_title = celui de Yoast" "$R" '.seo_title=="Title Yoast du client" and .status=="publish"'

step "8b. GET /post sans plugin SEO"
adm -X POST "$BASE/wp-json/seoghost-dev/v1/plugin" -d "{\"plugin\":\"$YOAST\",\"active\":false}" >/dev/null
R=$(sg "$BASE/wp-json/seoghost/v1/post?seoghost_id=$ID"); show "$(echo "$R" | jq '.content_raw |= .[0:120]')"
check "seo_title = nos metas" "$R" '.seo_title=="Guide v6 | SEO" and .meta_description=="Meta SEOGhost"'
R=$(publish "$(payload "Guide v8" '{"force":true}')"); SYNC=$(now)

step "9. Corbeille puis renvoi (conflit trashed, pas recréé)"
adm -X DELETE "$BASE/wp-json/wp/v2/posts/$PID" >/dev/null
R=$(publish "$(payload "Guide v9" "{\"if_unmodified_since\":\"$SYNC\"}")"); show "$R"
check "conflict trashed, même post_id" "$R" ".conflict and .reason==\"trashed\" and .post_id==$PID"
check "toujours à la corbeille" "$(dump "$PID")" '.status=="trash"'
R=$(sg "$BASE/wp-json/seoghost/v1/post?seoghost_id=$ID"); show "$(echo "$R" | jq '{ok,post_id,status,slug,changed_since_sync}')"
check "GET /post : status trash, slug d'origine" "$R" ".status==\"trash\" and .slug==\"$SLUG\""

step "10. Corbeille puis force (restauré)"
R=$(publish "$(payload "Guide v10" '{"force":true}')"); show "$R"; SYNC=$(now)
check "écrit, même post_id, publish" "$R" ".ok and (.conflict|not) and .post_id==$PID and .status==\"publish\""
check "restauré, slug d'origine" "$(dump "$PID")" ".status==\"publish\" and .slug==\"$SLUG\" and .title==\"Guide v10\""

step "11. Repli 1.0.4 : article sans hash, modifié après if_unmodified_since + 60 s (conflit)"
adm -X POST "$BASE/wp-json/seoghost-dev/v1/make-legacy" -d "{\"post_id\":$PID}" >/dev/null
adm -X POST "$BASE/wp-json/seoghost-dev/v1/set-modified" -d "{\"post_id\":$PID,\"gmt\":\"$(now)\"}" >/dev/null
R=$(publish "$(payload "Guide v11" "{\"if_unmodified_since\":\"$(ago 10M)\"}")"); show "$R"
check "conflict modified" "$R" '.conflict and .reason=="modified"'

step "11b. Repli 1.0.4 : modifié dans la marge de 60 s (écrit, hash posé)"
adm -X POST "$BASE/wp-json/seoghost-dev/v1/set-modified" -d "{\"post_id\":$PID,\"gmt\":\"$(ago 30S)\"}" >/dev/null
R=$(publish "$(payload "Guide v11b" "{\"if_unmodified_since\":\"$(ago 60S)\"}")"); show "$R"
check "écrit" "$R" '.ok and (.conflict|not)'
check "hash reposé" "$(dump "$PID")" '(.synced_hash|length)==64'

step "11c. Repli 1.0.4 sans if_unmodified_since (comme aujourd'hui : écrit)"
adm -X POST "$BASE/wp-json/seoghost-dev/v1/make-legacy" -d "{\"post_id\":$PID}" >/dev/null
R=$(publish "$(payload "Guide v11c")")
check "écrit" "$R" '.ok and (.conflict|not)'

step "12. Republication : brouillon puis publish (la date est réécrite)"
R=$(publish "$(payload "Guide v12" '{"force":true,"status":"archived"}')")
check "passé en brouillon" "$(dump "$PID")" '.status=="draft"'
R=$(publish "$(payload "Guide v12b" '{"force":true,"published_at":"2026-12-08T09:00:00Z"}')")
check "republié avec la nouvelle date" "$(dump "$PID")" '.status=="publish" and .date_gmt=="2026-12-08 09:00:00"'

step "13. GET /post inconnu"
R=$(sg "$BASE/wp-json/seoghost/v1/post?seoghost_id=00000000-0000-4000-8000-000000000000"); show "$R"
check "404 not_found" "$R" '.ok==false and .error=="not_found"'

step "14. Mises à jour automatiques du plugin"
au() { adm -X POST "$BASE/wp-json/seoghost-dev/v1/auto-update" -d "$1"; }
check "réglage absent (site déjà installé) : auto" "$(au '{"setting":"unset"}')" '.auto_update==true'
check "case décochée : pas forcé" "$(au '{"setting":0}')" '.auto_update==false'
check "case cochée : auto" "$(au '{"setting":1}')" '.auto_update==true'

printf '\n%d OK, %d FAIL\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
