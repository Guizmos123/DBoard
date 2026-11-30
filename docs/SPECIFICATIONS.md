# Spécifications produit

Dboard est une application personnelle native SwiftUI destinée au pilotage de Home Assistant.

## Décisions validées

- Les pages système ont une identité stable ; leur visibilité et leur ordre sont personnalisables. Les pages créées par l’utilisateur permettent aussi de modifier leur nom et leur icône SF Symbol.
- Les six pages initiales sont : Accueil, Lumières, Sécurité, Énergie, Climat et Autres.
- Accueil est obligatoire, toujours visible, non supprimable et directement accessible.
- Les pages peuvent être masquées et réorganisées ; les pages personnalisées peuvent être créées, renommées et supprimées avec confirmation.
- Jusqu’à cinq pages visibles sont présentées directement. Au-delà, les quatre premières restent dans la barre d’onglets et une destination « Plus » donne accès aux suivantes.
- La navigation principale repose sur un `TabView` natif. Chaque destination conserve sa propre pile de navigation et les Paramètres restent une feuille indépendante.
- La configuration des pages est enregistrée automatiquement dans un JSON `Codable` versionné et écrit atomiquement. Une configuration illisible n’est jamais remplacée sans une récupération explicitement confirmée.
- La galerie de cartes permet une sélection par modèle ou par équipement.
- Les cartes sont redimensionnables.
- Le mode édition suit les conventions iOS.
- Les modifications sont enregistrées automatiquement.
- Une suppression est immédiate, avec possibilité de l'annuler.
- Les détails sont présentés dans des feuilles natives.
- Le comportement au toucher s'adapte intelligemment au contexte.
- L'effet Glass est adaptatif.
- Les dégradés restent subtils et les animations riches mais ciblées.
- Les thèmes proposés sont Système, Clair et Sombre.
- Les prévisualisations utilisent les données Home Assistant réelles lorsqu'elles sont disponibles.
- Aucune nouvelle entité n'est suggérée automatiquement.
- L'export et l'import sont manuels, au format JSON, sans sauvegarde de secours automatique.
- SF Symbols constitue la bibliothèque principale d’icônes.
- Un catalogue MDI local et limité complète SF Symbols pour les équipements domotiques spécialisés.
- Toute icône inconnue ou invalide possède un symbole de secours explicite.
- Les Paramètres sont présentés depuis l’en-tête principal sous forme de feuille et utilisent une liste iOS native.
- Le menu Paramètres n’affiche que les destinations fonctionnelles ; Connexion, Entités, Navigation, Apparence et À propos utilisent une navigation push native.
- Le Laboratoire visuel permet de comparer localement trois reliefs de cartes — Diffuse Glass, Pure Glass et Relief physique — sans modifier le style global ni enregistrer ce choix expérimental.
- Les variantes de relief conservent strictement les mêmes dimensions, contenus, matériaux et couleurs d’état ; seules l’ombre, la bordure et le reflet supérieur diffèrent.
- La galerie C02-A expose exactement onze types de cartes — Lumière, Interrupteur / Prise, Capteur, Capteur binaire, Alarme, Scène / Script, Graphique, Consommation, Production solaire, Jauge et Résumé — plus l’organisation par vraie Section.
- La galerie permet de partir d’un type de carte ou d’un équipement Home Assistant. Elle recherche localement par nom, identifiant, domaine et métadonnées, puis ne propose que les associations compatibles.
- L’ajout configuré enregistre les `entityIDs` dans la section choisie. Une carte antérieure non configurée conserve son UUID, sa position et son format lorsqu’une association lui est ajoutée.
- Les équipements indisponibles restent sélectionnables. Une référence absente n’est jamais supprimée automatiquement et peut être remplacée en mode édition.
- Graphique et Résumé acceptent actuellement jusqu’à huit entités ; les autres types restent limités à une entité jusqu’à la configuration avancée C03/D01.
- En mode édition, toute carte sélectionnée peut ouvrir un éditeur transactionnel permettant de modifier son titre, son icône locale, ses équipements, son format et la visibilité du titre, de l’icône et des détails.
- L’aperçu de l’éditeur utilise le composant réel de carte. Annuler n’écrit rien ; Enregistrer effectue une mutation atomique unique sans modifier l’UUID, la section ou l’ordre logique.
- Les options de présentation absentes restent activées par défaut pour assurer la rétrocompatibilité des dashboards existants, sans migration JSON.
- Le Centre d’activité Glass Activity est une feuille native moyenne ou grande accessible par une cloche sans badge fictif. Ses trois synthèses filtrent Alertes, Mises à jour et Agenda.
- Une activité est marquée consultée uniquement à l’ouverture effective de son détail. L’état consulté ne résout pas une alerte et une activité résolue peut rester consultée ou non consultée.
- En l’absence de sources connectées, le Centre d’activité affiche un état explicite et aucune donnée de preview n’est présentée comme réelle.
- Le Centre d’activité agrège en lecture seule les notifications persistantes, les entités `update.*` actives et les événements des calendriers accessibles sur les sept prochains jours, via la connexion Home Assistant existante.
- Chaque source est indépendante : une erreur partielle n’efface ni ne bloque les activités des autres sources. Après une déconnexion, les derniers snapshots sont signalés comme non actualisés jusqu’à la resynchronisation.
- Aucune installation de mise à jour, suppression de notification persistante ou modification de calendrier n’est autorisée par le Centre d’activité.

## Grille des dashboards — décision GRID-01

- Sur iPhone, la grille de base comporte trois colonnes logiques et remplace le précédent modèle à deux colonnes.
- Une carte occupe une, deux ou trois colonnes.
- Les formats pris en charge sont `1×1`, `2×1`, `3×1`, `1×2`, `2×2`, `3×2` et `3×3`.
- Les formats peuvent être mélangés dans un même dashboard.
- Le placement est automatique et ne produit aucun chevauchement.
- L’ordre logique des cartes est conservé indépendamment de leur format.
- La disposition s’adapte à la largeur réellement disponible ; les trois colonnes sont des unités logiques, pas des largeurs fixes.
- Les cartes `1×1` utilisent obligatoirement une présentation compacte.
- Les cartes peuvent être redimensionnées pendant le mode édition, uniquement vers un format pris en charge.
- Les sections sont repliables et réorganisables.
- La configuration persistée conserve l’ordre, la section et le format des cartes, mais aucune coordonnée absolue.
- La composition respecte Dynamic Type et les réglages d’accessibilité, sans masquer ni superposer de contenu essentiel.
- Aux tailles Dynamic Type d’accessibilité, les formats logiques restent inchangés mais les cartes sont présentées en liste verticale pleine largeur afin de préserver leur lisibilité.
- Chaque page possède au minimum une section principale persistante. Les sections conservent leur ordre et leur état replié.
- Les configurations de cartes sont versionnées et conservent un UUID, un type, un format, des personnalisations facultatives et des références d’entités, sans coordonnée calculée ni secret.

## Mode édition — décision C01-A

- Toutes les pages système et personnalisées, y compris Accueil, proposent un mode édition éphémère par bouton explicite ou appui long sur une carte.
- Une seule page peut être en édition ; changer de page ou choisir « Terminé » ferme la session sans écriture supplémentaire.
- Les modifications de sections sont enregistrées au moment de chaque action validée. Il n’existe pas de bouton Enregistrer.
- En édition, le contenu interactif des cartes est neutralisé centralement et aucune commande Home Assistant ne doit être émise.
- Les cartes signalent l’édition par un indicateur visuel et une oscillation subtile qui n’altère pas leur géométrie. Reduce Motion conserve uniquement l’indication statique.
- Une section peut être ajoutée, renommée, repliée, dépliée, réorganisée ou supprimée lorsqu’elle est vide. Une page conserve toujours au moins une section.
- Les titres de sections sont nettoyés, non vides, limités à 60 caractères et ne servent jamais d’identifiant.
- La réorganisation conserve l’identifiant, le titre, le repli, les cartes et leur ordre interne, avec une mutation persistée par déplacement.
- Les pages vides restent éditables et n’acceptent aucune injection automatique de fixtures.
- La démonstration B03 est une surface locale non persistée. Elle ne représente pas les données personnelles de l’utilisateur.
- Le déplacement, le redimensionnement, la suppression et le transfert inter-sections des cartes ne font pas partie de C01-A.

## Réorganisation des cartes — décision C01-B

- En mode édition, les cartes peuvent être déplacées dans leur section ou vers une autre section dépliée de la même page.
- La prévisualisation conserve un ordre temporaire en mémoire et réutilise le moteur B03 ; aucune coordonnée, position de doigt ou frame n’est persistée.
- Entrer sur une carte cible place la carte avant celle-ci. Une cible explicite permet de la placer à la fin d’une section, y compris lorsqu’elle est vide.
- Une section repliée doit être dépliée avant de recevoir une carte.
- Un dépôt valide produit au plus une mutation atomique. Une destination inchangée, invalide ou annulée ne produit aucune écriture.
- Le déplacement conserve l’UUID et la configuration complète de la carte, sans changer son format et sans supprimer de carte.
- La carte déplacée suspend son jiggle ; les cartes voisines rejoignent leur nouvelle position avec une animation spring désactivée par Reduce Motion.
- VoiceOver propose les déplacements avant, après, vers la section précédente et vers la section suivante lorsqu’ils sont applicables.
- Les fixtures B03 restent en mémoire et constituent l’espace d’essai des sept formats ; elles ne sont jamais injectées dans un dashboard réel.
- C01-B n’active pas d’autoscroll continu pendant le geste afin de conserver des cibles de dépôt fiables.
# HOME-01 — Accueil de supervision

- Synthèses dédiées lumières, ouvrants, Alarmo et caméra, alimentées par les vrais états HA.
- Météo, climat intérieur et énergie optionnels, sans appel réseau tiers.
- Les valeurs inconnues, indisponibles et les sources absentes restent distinctes des états sûrs.
- Paramètres → Accueil contrôle les modules, sources, associations caméra et la durée de focus.
- Les commandes sensibles et le direct vidéo ne font pas partie de HOME-01.
- Les surfaces suivent la préférence globale Diffuse Glass, Pure Glass ou Raised, ainsi que
  Reduce Transparency, Reduce Motion et Dynamic Type.

## NOTIF-02

- Badge de cloche configurable : alertes et mises à jour activées par défaut, Agenda désactivé.
- Consultation et masquage persistent par identifiant stable et empreinte de révision.
- Le swipe « Masquer » reste strictement local et propose une annulation temporaire.
- Paramètres → Activité permet de restaurer les masquages et consultations.
- Une mise à jour compatible peut être installée après confirmation ; le paramètre `backup`
  n’est envoyé que lorsque la capacité HA correspondante est exposée.
- Une notification persistante peut être acquittée explicitement sur Home Assistant.

## HOME-UI-02

- Header Accueil aligné à gauche, actions Notifications et Paramètres conservées à droite.
- Résumé Maison compact et surfaces sans barre colorée répétitive.
- Détail Lumières limité aux lumières allumées et indisponibles, avec extinction sécurisée.
- Détail Ouvrants limité aux ouvertures et sources inconnues.
- Alarmo : Présence, Nuit et Désarmement selon capacités, sans prise en charge locale des codes.
- Groupes, inclusions et exclusions explicites sont fusionnés et dédupliqués.
- Météo et climat ont une hauteur commune et des détails issus exclusivement des attributs HA.
- Le badge utilise par défaut le mode Non consultées ; le mode Actives reste disponible.
