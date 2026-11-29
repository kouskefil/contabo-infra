# Stack gitlab

GitLab CE auto-heberge, derriere Caddy. Aucun secret dans cette stack :
le mot de passe initial du compte `root` est genere par GitLab au premier
demarrage.

## Premier demarrage

```bash
cd /srv/stacks/gitlab
docker compose up -d
docker compose logs -f gitlab          # Ctrl-C quand "gitlab Reconfigured!"
docker compose ps                      # attendre "healthy" (5 a 10 min)
```

Mot de passe initial de `root`, valable 24 h :

```bash
docker compose exec gitlab cat /etc/gitlab/initial_root_password
```

A faire immediatement apres la premiere connexion :

1. changer le mot de passe de `root` et le ranger dans le gestionnaire ;
2. activer la double authentification sur ce compte ;
3. verifier que l'inscription publique est bien fermee
   (Admin > Settings > General > Sign-up restrictions).

## Appliquer une modification de configuration

Le bloc `GITLAB_OMNIBUS_CONFIG` du compose est recopie dans
`/etc/gitlab/gitlab.rb` a chaque demarrage du conteneur. Apres un `git pull` :

```bash
cd /srv/stacks/gitlab
docker compose up -d --force-recreate
```

Pour appliquer sans recreer le conteneur :

```bash
docker compose exec gitlab gitlab-ctl reconfigure
```

## Sauvegarde locale

```bash
docker compose exec gitlab gitlab-backup create
docker compose exec gitlab ls -lh /var/opt/gitlab/backups
```

La sauvegarde ne contient PAS `/etc/gitlab` (secrets et configuration).
Les deux sont necessaires pour restaurer :

```bash
docker compose cp gitlab:/etc/gitlab/gitlab-secrets.json /srv/backups/gitlab/
```

## Mise a jour

GitLab publie des correctifs de securite tous les mois, parfois en urgence.

1. Lire les notes de version et surtout les etapes de migration obligatoires
   (GitLab impose parfois de passer par une version intermediaire).
2. `docker manifest inspect gitlab/gitlab-ce:<tag> > /dev/null && echo TAG_OK`
3. Sauvegarder avant (voir ci-dessus).
4. Changer le tag dans compose.yaml, commit, push, `git pull`, `up -d`.
5. Suivre `docker compose logs -f gitlab` : la migration de base peut durer
   plusieurs minutes.

## Limites connues

- Le clonage SSH affiche par l'interface ne fonctionne pas : le port 22 de
  l'hote est pris par sshd et celui du conteneur n'est pas publie.
  Utiliser les URL HTTPS avec un jeton d'acces.
- Les sauvegardes restent sur le VPS (choix assume, voir docs/decisions.md).
