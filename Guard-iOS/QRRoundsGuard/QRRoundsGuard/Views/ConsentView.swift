import SwiftUI

/// The consent screen, shown at the first scan, before iOS asks for the location. The text is the one in
/// docs/privacy-gdpr.md, section 7, word for word (French: the app is used by French guards). The DPO
/// contact is still a placeholder there; change it in both places together.
///
/// "J'ai compris, continuer" saves the consent, then iOS asks ("While Using the App"). "Pas maintenant"
/// asks nothing: checkpoints without a zone still work, those with a zone are refused, and this screen
/// comes back at the next scan of a checkpoint with a zone.
struct ConsentView: View {
    @ObservedObject var model: GuardModel

    var body: some View {
        NavigationStack {
            ScrollView {
                ConsentText()
                    .padding()
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button {
                        model.consentAccepted()
                    } label: {
                        Text("J'ai compris, continuer")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        model.consentDeclined()
                    } label: {
                        Text("Pas maintenant")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle("Votre position")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The text itself, also shown in Settings › Privacy. Each paragraph is ONE string literal (lines joined
/// with `\`): only a literal renders the **bold**; written as "a" + "b", the stars would show.
struct ConsentText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Votre position pendant les rondes")
                .font(.title2.bold())
            Text("""
                Pour prouver qu'une ronde a bien été faite, QR Rounds enregistre, **à chaque scan d'un point \
                de contrôle et uniquement à ce moment-là** :
                """)
            VStack(alignment: .leading, spacing: 4) {
                Text("• le point de contrôle scanné et l'heure du scan ;")
                Text("• votre position GPS à cet instant.")
            }
            Text("""
                Votre position **n'est jamais suivie en continu**, ni en dehors d'un scan, ni en dehors de vos \
                heures de travail. L'app ne fonctionne pas en arrière-plan.
                """)
            Text("""
                Ces données sont envoyées, chiffrées, au poste de supervision (le Mac de votre superviseur) \
                par le Wi-Fi du site. Elles ne vont sur aucun serveur Internet. Seul votre superviseur les \
                voit. Elles sont effacées automatiquement après **60 jours**, sauf en cas de litige sur une \
                ronde.
                """)
            Text("""
                Pourquoi : prouver le passage aux points de contrôle (intérêt légitime de l'employeur) et \
                refuser les faux scans. Votre position ne sert pas à contrôler vos pauses, votre vitesse ou \
                votre temps de travail.
                """)
            Text("""
                Vos droits : accès, rectification, effacement, limitation et opposition. Contact : [nom / \
                e-mail du DPO]. Vous pouvez aussi saisir la CNIL (cnil.fr).
                """)
            Text("""
                Vous pourrez refuser l'accès à la position dans la fenêtre suivante. Dans ce cas, les points \
                de contrôle sans zone restent utilisables ; ceux avec une zone seront refusés.
                """)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
