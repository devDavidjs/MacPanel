# MacPanel

[English](README.md) · **Français**

App macOS native (SwiftUI, macOS 26) pour gérer l'espace disque, nettoyer les caches et vérifier les paquets et fichiers.

## Installer

Il faut un Mac sous macOS 26 ou plus récent.

### Avec le fichier .dmg

1. Télécharge le `.dmg` de la [dernière version](https://github.com/devDavidjs/MacPanel/releases/latest), ouvre-le et glisse MacPanel dans **Applications**.
2. Ouvre MacPanel depuis Applications. macOS la bloque, car elle n'est pas encore validée par Apple.
3. Va dans **Réglages Système → Confidentialité et sécurité**, descends jusqu'au message sur MacPanel et clique sur **Ouvrir quand même**.

### Depuis le code source

Il faut aussi [Xcode](https://apps.apple.com/app/xcode/id497799835) (gratuit, à ouvrir une première fois pour terminer son installation) et [Homebrew](https://brew.sh/fr/).

Dans le Terminal, depuis le dossier du projet :

    brew install xcodegen
    scripts/build.sh --install

MacPanel est alors construite, placée dans Applications et ouverte.

### Au premier lancement

1. Clique sur **Ouvrir les Réglages** dans l'écran de bienvenue et active MacPanel dans **Accès complet au disque**. Sans cet accès, l'analyse reste incomplète.
2. Quitte MacPanel, puis rouvre-la.

L'icône de la barre des menus, l'ouverture à la connexion et l'alerte de disque presque plein se règlent dans **MacPanel → Réglages…**.

### Antivirus (facultatif)

La recherche de virus connus utilise [ClamAV](https://www.clamav.net). Dans **Fichiers et apps → Antivirus**, copie la commande proposée et colle-la dans le Terminal.

### Mettre à jour

MacPanel cherche une nouvelle version chaque jour et te propose de la télécharger. Tu peux le désactiver dans les réglages.

Quitte MacPanel, puis remplace-la par celle du nouveau `.dmg`, ou récupère la nouvelle version du projet et relance `scripts/build.sh --install`. Avec le `.dmg`, ou sans certificat de signature Apple sur le Mac, macOS peut redemander l'accès complet au disque après chaque mise à jour.

### Désinstaller

Désactive **Ouvrir à la connexion** dans les réglages, quitte MacPanel, puis mets-la à la corbeille depuis Applications.

## Développer

    scripts/build.sh            # construit dist/MacPanel.app
    scripts/build.sh --install  # et la place dans /Applications
    scripts/dmg.sh              # construit dist/MacPanel-<version>.dmg
    scripts/test.sh             # compile et lance les tests

Le projet Xcode est généré depuis `project.yml`.

### Publier une version

Enregistre tes changements dans un commit sur `main`, puis :

    scripts/release.sh 1.3

Les tests et le `.dmg` sont faits sur ton Mac. Si tout passe, et seulement dans ce cas, le script envoie le code et crée la release GitHub avec le `.dmg`. Il faut [GitHub CLI](https://cli.github.com) (`brew install gh`), connecté avec `gh auth login`.

## Organisation

- `Sources/Core` : le moteur, sans interface, couvert par `Tests/`.
- `Sources/Model` : l'état de chaque rubrique.
- `Sources/Views` : l'interface.

## Règles de sécurité

- Toute suppression passe par `DeletionGuard` ([SafeDelete.swift](Sources/Core/SafeDelete.swift)), qui refuse ce qui n'est pas explicitement autorisé.
- La suppression définitive est réservée aux caches et aux dossiers que les outils recréent. Le reste va à la corbeille.
- Docker est nettoyé par ses propres commandes, sans jamais toucher aux volumes.
- Un dossier de projet suivi par Git n'est jamais proposé.
- Seuls le nom et la version des paquets quittent le Mac, vers [OSV.dev](https://osv.dev). La recherche de mises à jour lit la dernière release sur GitHub, sans rien envoyer d'autre.

## Traduire

L'app suit la langue du Mac : français ou anglais, et anglais pour toutes les autres. Les textes sont dans `Resources/Localizable.xcstrings`, à ouvrir avec Xcode pour ajouter une langue (à déclarer aussi dans `CFBundleLocalizations`, dans `project.yml`). Dans le code, un texte affiché s'écrit en français dans une vue SwiftUI ou avec `tr("…")`. `scripts/test.sh` échoue s'il manque une traduction.

## Licence

[MIT](LICENSE)
