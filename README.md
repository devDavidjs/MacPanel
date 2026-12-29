# MacPanel

App macOS native (SwiftUI, macOS 26) pour gérer l'espace disque, nettoyer les caches et vérifier les paquets et fichiers.

## Installer

Il faut un Mac sous macOS 26 ou plus récent, [Xcode](https://apps.apple.com/app/xcode/id497799835) (gratuit, à ouvrir une première fois pour terminer son installation) et [Homebrew](https://brew.sh/fr/).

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

Récupère la nouvelle version du projet et relance `scripts/build.sh --install`. Sans certificat de signature Apple sur le Mac, macOS peut redemander l'accès complet au disque après chaque mise à jour.

### Désinstaller

Désactive **Ouvrir à la connexion** dans les réglages, quitte MacPanel, puis mets-la à la corbeille depuis Applications.

## Développer

    scripts/build.sh            # construit dist/MacPanel.app
    scripts/build.sh --install  # et la place dans /Applications
    scripts/test.sh             # compile et lance les tests

Le projet Xcode est généré depuis `project.yml`.

## Organisation

- `Sources/Core` : le moteur, sans interface, couvert par `Tests/`.
- `Sources/Model` : l'état de chaque rubrique.
- `Sources/Views` : l'interface.

## Règles de sécurité

- Toute suppression passe par `DeletionGuard` ([SafeDelete.swift](Sources/Core/SafeDelete.swift)), qui refuse ce qui n'est pas explicitement autorisé.
- La suppression définitive est réservée aux caches et aux dossiers que les outils recréent. Le reste va à la corbeille.
- Docker est nettoyé par ses propres commandes, sans jamais toucher aux volumes.
- Un dossier de projet suivi par Git n'est jamais proposé.
- Seuls le nom et la version des paquets quittent le Mac, vers [OSV.dev](https://osv.dev).
