CREATE TABLE claims (id TEXT PRIMARY KEY, owner TEXT NOT NULL, creator TEXT NOT NULL, channel TEXT NOT NULL, fandom TEXT NOT NULL, story TEXT NOT NULL, characters TEXT NOT NULL, kind TEXT NOT NULL, concept TEXT NOT NULL, created INTEGER NOT NULL);
--> statement-breakpoint
CREATE TABLE reports (id TEXT PRIMARY KEY, owner TEXT NOT NULL, subject TEXT NOT NULL, channel TEXT NOT NULL, description TEXT NOT NULL, evidence TEXT NOT NULL, contact TEXT NOT NULL, created INTEGER NOT NULL, status TEXT NOT NULL DEFAULT 'pending', summary TEXT NOT NULL DEFAULT '');
