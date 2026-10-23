# Spécifications produit

Dboard est une application personnelle native SwiftUI destinée au pilotage de Home Assistant.

## Décisions validées

- Les pages sont hybrides et toutes personnalisables.
- Les six pages initiales sont : Accueil, Lumières, Sécurité, Énergie, Climat et Autres.
- Les onglets peuvent être ajoutés, masqués, réorganisés et créés par l'utilisateur.
- Leur débordement est géré par une navigation secondaire.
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
